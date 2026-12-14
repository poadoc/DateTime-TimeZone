# DateTime::TimeZone::System: the bundled rules win over older OS rules. Each case has a zoneinfo
# folder of its own, so the result does not depend on the tzdata version of the host.
use strict;
use warnings;

use lib 't/lib';
use T::RequireDateTime;

use DateTime;
use DateTime::TimeZone;
use Test::More;
use File::Copy ();
use File::Temp ();
use Storable   ();

my $SYSTEM_CLASS  = 'DateTime::TimeZone::System';
my $BUNDLED_CLASS = 'DateTime::TimeZone::America::Regina';
my $HOST_ZONE_FILE
    = "$DateTime::TimeZone::System::ZONEINFO_DIR/America/Regina";
my $BUNDLED_VERSION = DateTime::TimeZone::Catalog->OlsonVersion;
my $NO_VERSION_RE   = qr/no[ ]tzdata[ ]version[ ]in/x;

plan skip_all => "the OS tzdata has no file $HOST_ZONE_FILE"
    if !-f $HOST_ZONE_FILE;

my ( $year, $letters ) = $BUNDLED_VERSION =~ /\A([0-9]{4})([a-z]+)\z/x
    or die "unexpected form of the bundled version '$BUNDLED_VERSION'\n";
my $older_version = sprintf '%dz', $year - 1;
my $newer_version = sprintf '%da', $year + 1;

test_winner(
    'an older year', version_line($older_version),
    $BUNDLED_CLASS
);
SKIP: {
    skip "$BUNDLED_VERSION is the first version of its year", 2
        if $letters eq 'a';
    test_winner(
        'an older letter', version_line("${year}a"),
        $BUNDLED_CLASS
    );
}
test_winner(
    'the same version', version_line($BUNDLED_VERSION),
    $SYSTEM_CLASS
);
test_winner( 'a newer year', version_line($newer_version), $SYSTEM_CLASS );
test_winner(
    'the version after z', version_line("${year}za"),
    $SYSTEM_CLASS
);
test_winner(
    'an older version with a data form',
    version_line("$older_version-rearguard"), $BUNDLED_CLASS
);
test_winner(
    'the same version with a data form',
    version_line("$BUNDLED_VERSION-rearguard"), $SYSTEM_CLASS
);
test_winner(
    'a newer version with a data form',
    version_line("$newer_version-rearguard"), $SYSTEM_CLASS
);
test_winner( 'no version file',       undef, $SYSTEM_CLASS, $NO_VERSION_RE );
test_winner( 'an empty version file', q{},   $SYSTEM_CLASS, $NO_VERSION_RE );
test_winner(
    'a version file of another form', "Z Europe/Prague 1 - CET\n",
    $SYSTEM_CLASS,                    $NO_VERSION_RE
);

test_zone_that_only_the_os_has();
test_older_os_without_the_zone_file();
test_system_zone_thaws_with_bundled_rules();
test_every_bundled_class_is_in_the_catalog();

done_testing();

#   input:  '2026f-rearguard'
#   output: "# version 2026f-rearguard\n"
sub version_line {
    my ($version) = @_;
    return "# version $version\n";
}

# Which class a zone gets for the first line of tzdata.zi, and which warning a process gives.
sub test_winner {
    my ( $case, $version_file, $expected_class, $expected_warning ) = @_;

    my $folder = zoneinfo_folder( $version_file, 'America/Regina' );
    local $DateTime::TimeZone::System::ZONEINFO_DIR = "$folder";
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    my @classes
        = map { ref DateTime::TimeZone->new( name => $_ ) }
        qw( America/Regina America/Regina Canada/Saskatchewan );
    is_deeply( \@classes, [ ($expected_class) x 3 ], "$case: the winner" );
    if ($expected_warning) {
        is( scalar @warnings, 1, "$case: one warning for all zones" );
        like( $warnings[0], $expected_warning, "$case: the warning" );
    }
    else {
        is_deeply( \@warnings, [], "$case: no warning" );
    }
    return;
}

# A new zone of the OS must work also where the bundled rules are newer: there is no other source.
sub test_zone_that_only_the_os_has {
    my $folder = zoneinfo_folder( version_line('1996a'), 'America/New_Zone' );
    local $DateTime::TimeZone::System::ZONEINFO_DIR = "$folder";
    is(
        ref DateTime::TimeZone->new( name => 'America/New_Zone' ),
        $SYSTEM_CLASS, 'older OS rules: a zone that only the OS has works'
    );
    return;
}

# The bundled rules win here, so the missing file changes nothing and needs no warning.
sub test_older_os_without_the_zone_file {
    my $folder = zoneinfo_folder( version_line('1996a') );
    local $DateTime::TimeZone::System::ZONEINFO_DIR = "$folder";
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    is(
        ref DateTime::TimeZone->new( name => 'America/Regina' ),
        $BUNDLED_CLASS, 'older OS rules without the file: the bundled class'
    );
    is_deeply(
        \@warnings, [],
        'older OS rules without the file: no warning'
    );
    return;
}

# A zone saved on a server with new OS rules can come to a container with older ones.
sub test_system_zone_thaws_with_bundled_rules {
    my $new_folder = zoneinfo_folder(
        version_line($newer_version),
        'America/Regina'
    );
    my $old_folder
        = zoneinfo_folder( version_line('1996a'), 'America/Regina' );
    my $saved = do {
        local $DateTime::TimeZone::System::ZONEINFO_DIR = "$new_folder";
        my $zone = DateTime::TimeZone->new( name => 'America/Regina' );
        is( ref $zone, $SYSTEM_CLASS, 'the saved zone has the OS rules' );
        Storable::nfreeze(
            DateTime->new( year => 2026, time_zone => $zone ) );
    };
    local $DateTime::TimeZone::System::ZONEINFO_DIR = "$old_folder";
    my $thawed = Storable::thaw($saved);
    is(
        ref $thawed->time_zone, $BUNDLED_CLASS,
        'a zone saved with the OS rules comes back with the newer bundled ones'
    );
    is(
        $thawed->time_zone->offset_for_datetime($thawed), -21_600,
        'the zone that came back gives an offset'
    );
    return;
}

# The module asks the catalog whether it has rules of its own for a zone, so a class that the
# catalog leaves out would lose against older OS rules.
sub test_every_bundled_class_is_in_the_catalog {
    my ($folder) = $INC{'DateTime/TimeZone/Catalog.pm'} =~ m{\A(.*)/[^/]+\z}x;
    my %in_catalog
        = map { class_of_name($_) => 1 } DateTime::TimeZone->all_names;
    my ( @missing_names, $class_count );
    foreach my $file ( glob "$folder/*/*.pm $folder/*/*/*.pm" ) {
        open my $fh, '<', $file or die "cannot read $file: $!";
        my $text = do { local $/ = undef; <$fh> };
        close $fh or die "cannot read $file: $!";
        next if $text !~ /^sub[ ]olson_version\b/mx;
        $class_count++;
        my ($class) = $text =~ /^package[ ]DateTime::TimeZone::([\w:]+);/mx;
        push @missing_names, $class if !$in_catalog{$class};
    }
    cmp_ok( $class_count, '>', 300, 'the module has bundled classes' );
    is_deeply( \@missing_names, [], 'the catalog has every bundled class' );
    return;
}

#   input:  'America/Port-au-Prince'
#   output: 'America::Port_au_Prince'
sub class_of_name {
    my ($name) = @_;
    $name =~ s{/}{::}g;            # a part of the name is a part of the class
    $name =~ s/-(\d)/_Minus$1/;    # "-" before a digit is a sign: Etc/GMT-1
    $name =~ s/\+/_Plus/;          # "+" is a sign: Etc/GMT+1
    $name =~ s/-/_/g;              # a class name cannot hold "-"
    return $name;
}

# A zoneinfo folder with a tzdata.zi of the given text (none for undef) and the given zones, each
# with the rules of America/Regina of the host.
sub zoneinfo_folder {
    my ( $version_file, @zone_names ) = @_;

    my $folder = File::Temp->newdir;
    if ( defined $version_file ) {
        open my $fh, '>', "$folder/tzdata.zi"
            or die "cannot write $folder/tzdata.zi: $!";
        print {$fh} $version_file or die "cannot write tzdata.zi: $!";
        close $fh                 or die "cannot write tzdata.zi: $!";
    }
    foreach my $name (@zone_names) {
        my ($region) = split m{/}x, $name;
        if ( !-d "$folder/$region" ) {
            mkdir "$folder/$region"
                or die "cannot create $folder/$region: $!";
        }
        File::Copy::copy( $HOST_ZONE_FILE, "$folder/$name" )
            or die "cannot copy $HOST_ZONE_FILE: $!";
    }
    return $folder;
}
