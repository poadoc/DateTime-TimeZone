# DateTime::TimeZone::System: the switch of DateTime::TimeZone->new to the OS tzdata. Needs the OS
# tzdata files in /usr/share/zoneinfo.
use strict;
use warnings;

use lib 't/lib';
use T::RequireDateTime;

use DateTime;
use DateTime::TimeZone;
use Test::More;
use B ();
use DateTime::TimeZone::Tzfile;
use File::Copy       ();
use File::Temp       ();
use Params::Classify ();
use Scalar::Util     ();
use Storable         ();

my $SYSTEM_CLASS = 'DateTime::TimeZone::System';
my $ZONEINFO_DIR = $DateTime::TimeZone::System::ZONEINFO_DIR;

plan skip_all => "the OS tzdata is not in $ZONEINFO_DIR"
    if !-f "$ZONEINFO_DIR/Europe/Prague";

foreach my $name (qw(America/Regina Europe/Berlin EST5EDT)) {
    is(
        ref DateTime::TimeZone->new( name => $name ), $SYSTEM_CLASS,
        "$name reads the OS rules"
    );
}
is(
    DateTime::TimeZone->new( name => 'Europe/Kiev' )->name, 'Europe/Kyiv',
    'a link keeps the name that the bundled catalog reports'
);
foreach my $name (qw(UTC floating +0300 Etc/GMT+4)) {
    isnt(
        ref DateTime::TimeZone->new( name => $name ), $SYSTEM_CLASS,
        "$name keeps its bundled class"
    );
}
{
    local $ENV{TZ} = 'Europe/Prague';
    is(
        ref DateTime::TimeZone->new( name => 'local' ), $SYSTEM_CLASS,
        'local gives the OS rules of the Olson name of the host'
    );
}
ok(
    DateTime::TimeZone->is_valid_name('America/Regina'),
    'an OS zone is a valid name'
);
ok(
    !DateTime::TimeZone->is_valid_name('No/Such_Zone'),
    'an unknown name is not valid'
);
ok(
    !DateTime::TimeZone->is_valid_name('../../etc/passwd'),
    'a path is not a zone name'
);
foreach my $name (qw(right/Europe/Prague posix/Europe/Prague)) {
SKIP: {
        skip "the OS has no file $name", 1 if !-f "$ZONEINFO_DIR/$name";
        ok(
            !DateTime::TimeZone->is_valid_name($name),
            "$name is a file of the OS, not a zone name"
        );
    }
}

test_name_stays_in_zoneinfo_folder();

test_missing_zone_keeps_bundled_rules();

test_link_reads_target_file();

# DST is 1 or 0, as with the bundled classes: callers compare it as a number.
{
    my $winter = DateTime->new(
        year      => 2026, month => 1,
        time_zone => 'Europe/Prague'
    );
    my $summer = DateTime->new(
        year      => 2026, month => 7,
        time_zone => 'Europe/Prague'
    );
    is( $winter->is_dst, 0, 'a winter time is not DST, as 0' );
    is( $summer->is_dst, 1, 'a summer time is DST, as 1' );
}

# Porta::Time::DateTime matches this text to move a time out of a DST gap. The gap is the next
# change of the file where the offset goes up, so the test does not depend on future rules.
{
    my $santiago = DateTime::TimeZone->new( name => 'America/Santiago' );
    my $gap      = first_local_time_in_last_gap($santiago);
    my $created  = eval {
        DateTime->new( %{$gap}, time_zone => $santiago );
        1;
    };
    ok( !$created, 'a local time in a DST gap dies' );
    is(
        $@, "Invalid local time for date in time zone: America/Santiago\n",
        'the DST gap dies with the bundled text'
    );

    my $die_handler_calls = 0;
    local $SIG{__DIE__} = sub { $die_handler_calls++ };
    my $created_again = eval {
        DateTime->new( %{$gap}, time_zone => $santiago );
        1;
    };
    ok( !$created_again, 'the DST gap dies again' );
    is(
        $die_handler_calls, 1,
        'a die handler of the caller sees one error for a DST gap'
    );

    local $@ = 'an error of the caller';
    DateTime->new( year => 2026, month => 6, time_zone => $santiago );
    is(
        $@, 'an error of the caller',
        'a valid local time keeps $@ of the caller'
    );
}

# The local time 30 minutes after the last transition of the zone where the offset goes up: it is
# in the gap, because the clock skips at least that much. A slim zone file has no future
# transitions, so the search takes the last one, past or future.
#   input:  America/Santiago
#   output: { year => 2037, month => 9, day => 6, hour => 0, minute => 30 }
sub first_local_time_in_last_gap {
    my ($zone) = @_;
    foreach my $transition ( reverse @{ $zone->{trn_times} } ) {
        my $epoch
            = ( $transition->[0] - 719_163 ) * 86_400 + $transition->[1];
        my ( $before, $after ) = map {
            $zone->offset_for_datetime( DateTime->from_epoch( epoch => $_ ) )
        } $epoch - 1, $epoch;
        next if $after - $before < 3_600;
        my $local = DateTime->from_epoch( epoch => $epoch + $before + 1_800 );
        return { map { $_ => $local->$_ } qw(year month day hour minute) };
    }
    die 'no transition where the offset goes up in ' . $zone->name . "\n";
}

is(
    DateTime::TimeZone->new( name => 'Asia/Dubai' )->has_dst_changes, 0,
    'a zone without DST has no DST changes, as 0'
);
is(
    DateTime::TimeZone->new( name => 'Europe/Prague' )->has_dst_changes, 1,
    'a zone with DST has DST changes, as 1'
);

# is_dst gives the DST flag of the OS file. On RHEL and Oracle Linux the tzdata build has positive
# DST only, so Irish summer time is DST there, as callers such as Porta::Time::DateTime expect.
{
    my $summer = DateTime->new(
        year      => 2026, month => 7,
        time_zone => 'Europe/Dublin'
    );
    my $file_flag = DateTime::TimeZone::Tzfile->new(
        name     => 'Europe/Dublin',
        filename => "$ZONEINFO_DIR/Europe/Dublin"
    )->is_dst_for_datetime($summer) ? 1 : 0;
    is(
        $summer->is_dst, $file_flag,
        'Europe/Dublin: is_dst gives the DST flag of the OS file'
    );
}

is(
    DateTime::TimeZone->new( name => 'America/Regina' ),
    DateTime::TimeZone->new( name => 'America/Regina' ),
    'a process reads a zone file once'
);

test_bundled_zone_thaws_with_os_rules();

# Storable loads the class of a saved zone by itself, so a process that has not loaded DateTime yet
# must still read a saved DateTime with a zone of the OS rules. The new process gets @INC of this
# test, so it loads the same modules also when the test runs without PERL5LIB.
{
    my $saved = Storable::nfreeze(
        DateTime->new( year => 2026, time_zone => 'Europe/Prague' ) );
    my $thaw = 'print ref Storable::thaw( pack q{H*}, shift )->time_zone';
    open my $child, '-|', $^X, ( map {"-I$_"} grep { !ref } @INC ),
        '-MStorable', '-e', $thaw,
        unpack( 'H*', $saved )
        or die "cannot start perl: $!";
    my $read = do { local $/ = undef; <$child> };
    close $child or diag("the new process failed: $?");
    is(
        $read, 'DateTime::TimeZone::System',
        'a new process reads a saved zone of the OS rules'
    );
}

# The local range cache must give the answer of DateTime::TimeZone::Tzfile without the cache, also
# around a transition, in a DST gap and in an overlap, in any order of calls.
{
    package LocalTime;    ## no critic (Modules::ProhibitMultiplePackages)

    sub new {
        my ( $class, $seconds ) = @_;
        return bless [ int( $seconds / 86_400 ), $seconds % 86_400 ], $class;
    }
    sub local_rd_values { return ( @{ $_[0] }, 0 ) }
}

sub answer_of {
    my ( $zone, $local_time ) = @_;
    my $offset = eval { $zone->offset_for_local_datetime($local_time) };
    return defined $offset ? $offset : 'GAP';
}
foreach my $name (
    qw(Europe/Prague America/Santiago Europe/Dublin Australia/Lord_Howe Asia/Kolkata Europe/Moscow)
) {
    my $cached    = DateTime::TimeZone->new( name => $name );
    my $reference = DateTime::TimeZone::Tzfile->new(
        name     => $name,
        filename => "$ZONEINFO_DIR/$name"
    );
    my @local_seconds;
    foreach my $transition ( @{ $reference->{trn_times} } ) {
        my $utc_seconds = $transition->[0] * 86_400 + $transition->[1];
        foreach my $offset ( @{ $reference->{offsets} } ) {
            push @local_seconds,
                map { $utc_seconds + $offset + $_ * 600 } -6 .. 6;
        }
    }
    cmp_ok(
        scalar @local_seconds, '>', 100,
        "$name has transitions to check"
    );
    my @differences = grep {
        answer_of( $cached, LocalTime->new($_) ) ne
            answer_of( $reference, LocalTime->new($_) )
    } @local_seconds, reverse @local_seconds;
    is(
        scalar @differences, 0,
        "$name: the cache gives the Tzfile answer around every transition"
    );
}

# The cache reads these internals of Tzfile, so a new Tzfile with another form fails here.
{
    my @names = grep {m{/}} DateTime::TimeZone->all_names;
    cmp_ok( scalar @names, '>', 300, 'the catalog has zone names to check' );
    my ( @wrong_names, $checked_zones );
    foreach my $name (@names) {
        my $zone = DateTime::TimeZone->new( name => $name );
        next if ref $zone ne $SYSTEM_CLASS;
        $checked_zones++;
        push @wrong_names, $name if !tzfile_internals_hold($zone);
    }
    cmp_ok(
        $checked_zones, '>', 300,
        'the check reads the OS file of most zones'
    );
    is_deeply(
        \@wrong_names, [],
        'every zone has the Tzfile internals that the cache reads'
    );
}

sub tzfile_internals_hold {
    my ($zone) = @_;
    my ( $transitions, $observances, $offsets )
        = @{$zone}{qw(trn_times obs_types offsets)};
    return 0 if @$observances != @$transitions + 1;
    foreach my $index ( 0 .. $#$observances ) {
        return 0
            if !observance_has_known_form(
            $observances->[$index],
            $index == $#$observances
            );
    }
    my $previous = -9**9**9;
    foreach my $transition (@$transitions) {
        return 0
            if ref $transition ne 'ARRAY'
            || $transition->[1] < 0
            || $transition->[1] >= 86_400;
        my $seconds = $transition->[0] * 86_400 + $transition->[1];
        return 0 if $seconds <= $previous;
        $previous = $seconds;
    }
    my %unique_offsets;
    @unique_offsets{@$offsets} = ();
    my @sorted_unique = sort { $a <=> $b } keys %unique_offsets;
    return "@sorted_unique" eq "@$offsets";
}

# An observance is an [offset, is_dst, name] array or a "no rules" string; the last one can also be
# a rule object that answers has_dst_changes.
sub observance_has_known_form {
    my ( $observance, $is_last ) = @_;
    return $observance->[0] =~ /\A-?\d+\z/x if ref $observance eq 'ARRAY';
    return 1
        if !ref $observance
        && $observance =~ /\A(?:zone[ ]disuse|missing[ ]data)\z/x;
    return
           $is_last
        && Scalar::Util::blessed($observance)
        && $observance->can('has_dst_changes');
}

# After the last transition, a zone with one offset keeps a range too, and answers as Tzfile.
{
    my $kolkata   = DateTime::TimeZone->new( name => 'Asia/Kolkata' );
    my $reference = DateTime::TimeZone::Tzfile->new(
        name     => 'Asia/Kolkata',
        filename => "$ZONEINFO_DIR/Asia/Kolkata"
    );
    my $start = DateTime->new( year => 2020, time_zone => 'UTC' )
        ->utc_rd_as_seconds;
    my @differences = grep {
        answer_of( $kolkata, LocalTime->new($_) ) ne
            answer_of( $reference, LocalTime->new($_) )
        }
        map { $start + $_ * 7_919 } 0 .. 40_000;
    is(
        scalar @differences, 0,
        'Asia/Kolkata: the cache gives the Tzfile answer after the last transition'
    );
    ok(
        $kolkata->{_last_local_range},
        'Asia/Kolkata keeps a range after the last transition'
    );
}

# Only a DST gap gets the bundled text: a time with no rules in the file keeps the text of Tzfile.
{
    my $folder = File::Temp->newdir;
    write_tzif_with_empty_rule("$folder/Test/No_Rules");
    local $DateTime::TimeZone::System::ZONEINFO_DIR = "$folder";
    my $zone = DateTime::TimeZone::System->find(
        requested_name => 'Test/No_Rules',
        reported_name  => 'Test/No_Rules'
    );
    foreach my $case ( [ 1960, 'zone disuse' ], [ 2000, 'missing data' ] ) {
        my ( $year, $cause ) = @$case;
        my $created_in_year
            = eval { DateTime->new( year => $year, time_zone => $zone ); 1 };
        ok( !$created_in_year, "a local time in $year dies" );
        like(
            $@, qr/\Qdue to $cause\E/,
            "a local time in $year dies with the Tzfile cause '$cause'"
        );
    }
}

# A TZif version 2 file: "zzz" (no zone) until 1970, then +01:00 "ABC", then an empty rule, which
# means no data after the last transition.
sub write_tzif_with_empty_rule {
    my ($file)        = @_;
    my $abbreviations = "zzz\0ABC\0";
    my $types         = pack( 'l>CC', 0, 0, 0 ) . pack( 'l>CC', 3600, 0, 4 );
    my $header        = sub {
        'TZif2'
            . "\0" x 15
            . pack( 'N6', 0, 0, 0, 1, 2, length $abbreviations );
    };
    my $version1
        = $header->()
        . pack( 'l>', 0 )
        . pack( 'C',  1 )
        . $types
        . $abbreviations;
    my $version2
        = $header->()
        . pack( 'q>', 0 )
        . pack( 'C',  1 )
        . $types
        . $abbreviations . "\n\n";
    my ($folder)
        = $file =~ m{\A(.*)/}x;   # the folder: the path without its last part
    mkdir $folder or die "cannot create $folder: $!";
    open my $fh, '>:raw', $file or die "cannot write $file: $!";
    print {$fh} $version1, $version2 or die "cannot write $file: $!";
    close $fh or die "cannot write $file: $!";
    return;
}

# Rating speed depends on the C version of Params::Classify, which Tzfile calls for each time. A
# build without a C compiler gets the pure Perl version, which is right but slower.
diag('Params::Classify runs its pure Perl version, so Tzfile is slower')
    if !B::svref_2object( \&Params::Classify::is_ref )->XSUB;

done_testing();

# A name must not reach a TZif file outside the zoneinfo folder.
sub test_name_stays_in_zoneinfo_folder {
    my $folder = File::Temp->newdir;
    mkdir "$folder/zoneinfo" or die "cannot create $folder/zoneinfo: $!";
    File::Copy::copy( "$ZONEINFO_DIR/Europe/Prague", "$folder/Outside" )
        or die "cannot copy a zone file: $!";
    local $DateTime::TimeZone::System::ZONEINFO_DIR = "$folder/zoneinfo";
    ok(
        !DateTime::TimeZone::System->find(
            requested_name => '../Outside',
            reported_name  => '../Outside'
        ),
        'a name with ".." does not read a file outside the zoneinfo folder'
    );
}

# A zone name that the OS lacks keeps the bundled rules, with one warning for the name.
sub test_missing_zone_keeps_bundled_rules {
    my $folder = File::Temp->newdir;
    local $DateTime::TimeZone::System::ZONEINFO_DIR = "$folder";
    my @warnings;
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    my @classes
        = map { ref DateTime::TimeZone->new( name => 'Pacific/Chatham' ) }
        1 .. 2;
    is_deeply(
        \@classes, [ ('DateTime::TimeZone::Pacific::Chatham') x 2 ],
        'a name that the OS lacks keeps the bundled class'
    );
    is( scalar @warnings, 1, 'a name that the OS lacks gives one warning' );
}

# A link with no file of its own reads the file of its target zone.
sub test_link_reads_target_file {
    my $folder = File::Temp->newdir;
    mkdir "$folder/Europe" or die "cannot create $folder/Europe: $!";
    File::Copy::copy( "$ZONEINFO_DIR/Europe/Kyiv", "$folder/Europe/Kyiv" )
        or die "cannot copy a zone file: $!";
    local $DateTime::TimeZone::System::ZONEINFO_DIR = "$folder";
    my $zone = DateTime::TimeZone::System->find(
        requested_name => 'Test/Link_Without_File',
        reported_name  => 'Europe/Kyiv'
    );
    is(
        $zone && $zone->name, 'Europe/Kyiv',
        'a link without a file reads the file of its target zone'
    );
}

# A zone saved by a process with the bundled rules comes back with the OS rules.
sub test_bundled_zone_thaws_with_os_rules {
    require DateTime::TimeZone::America::Chicago;
    my $bundled = DateTime::TimeZone::America::Chicago->instance(
        name     => 'America/Chicago',
        is_olson => 1
    );
    my $thawed = Storable::thaw( Storable::nfreeze($bundled) );
    is(
        ref $thawed, $SYSTEM_CLASS,
        'a zone saved with the bundled rules comes back with the OS rules'
    );
    is( $thawed->name, 'America/Chicago', 'the thawed zone keeps its name' );
}
