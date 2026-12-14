package DateTime::TimeZone::System;

# A time zone that reads its rules from the OS tzdata (/usr/share/zoneinfo), so a tzdata update and
# a restart give Perl the new rules without a new release of this module. DateTime::TimeZone->new
# returns it for an Olson name when the OS has a file for that name and its rules are not older than
# the bundled ones.
#
# The object is a DateTime::TimeZone::Tzfile, which reads the file, and a DateTime::TimeZone, so
# isa checks, is_valid_name and Storable work as for the bundled classes.

use strict;
use warnings;

use DateTime::TimeZone::Tzfile ();
use Scalar::Util               ();

# Load DateTime::TimeZone here too: Storable can load this module first to thaw a saved zone, and
# the STORABLE_thaw of the zone is in DateTime::TimeZone.
use parent 'DateTime::TimeZone::Tzfile', 'DateTime::TimeZone';

our $ZONEINFO_DIR = '/usr/share/zoneinfo';

# A zone name is one or more parts of letters, digits, "_", "+" and "-", joined by "/".
# This keeps the name inside the zoneinfo folder: no "..", no absolute path.
my $ZONE_NAME_RE = qr{\A [A-Za-z0-9_+-]+ (?:/[A-Za-z0-9_+-]+)* \z}x;

# The folders right/ and posix/ are not zone names of the catalog. Tzfile reads a right/ file wrong,
# because it skips the leap seconds that the transition times of that file count.
my $NOT_A_ZONE_FOLDER_RE = qr{\A (?:right|posix) /}x;
my $TZIF_MAGIC           = 'TZif';
my $VERSION_FILE         = 'tzdata.zi';

# A process reads each zone file once, so new rules apply after a restart of the service.
my %zone_cache;

# The zone for a requested name, or undef when the OS has no TZif file for it.
#   input:  requested 'Europe/Kiev', reported 'Europe/Kyiv' (the bundled link target)
#   output: a zone that reads /usr/share/zoneinfo/Europe/Kiev and whose name is 'Europe/Kyiv'
sub find {
    my ( $class, %args ) = @_;

    my ( $requested_name, $reported_name )
        = @args{qw(requested_name reported_name)};
    my $cache_key = "$requested_name\0$reported_name";
    return $zone_cache{$cache_key} if exists $zone_cache{$cache_key};

    # A link name can have no file of its own, for example an upper-case name or a link of the
    # "backward" file that the OS does not install, so the file of the target zone serves too.
    my $file = _tzif_file($requested_name) // _tzif_file($reported_name);
    return if !defined $file;

    # A broken TZif file dies here with the error of Tzfile. The bundled rules are not a fallback,
    # because they can be older than the OS rules without a sign.
    my $zone = $class->SUPER::new(
        filehandle => _open_as_version_3($file),
        name       => $reported_name,
        category   => ( split m{/}x, $reported_name, 2 )[0],
        is_olson   => 1,
    );
    $zone_cache{$cache_key} = $zone;

    return $zone;
}

# Whether the rules of the OS are older than a tzdata version. A container or an old host can have
# older files than this module, and then the bundled rules are the right ones.
#
# With no readable version the answer is "no", with one warning: the files of the OS are there on
# purpose, and to ignore them without a sign would keep old rules after each tzdata update.
#   input:  '2026f' on an OS with "# version 2024b-rearguard"
#   output: true
sub is_older_than {
    my ( undef, $version ) = @_;

    my $os_version = _os_version();
    return 0 if !defined $os_version;

    # A version is a year of 4 digits and letters that go a..z, za, zb, so it sorts as a string.
    return $os_version lt $version;
}

# The tzdata version of the OS, or undef when it cannot be read. A process reads it once per
# folder, so all its zones follow one answer, as they do with the zone files.
{
    my %version_of_folder;

    sub _os_version {
        return $version_of_folder{$ZONEINFO_DIR}
            if exists $version_of_folder{$ZONEINFO_DIR};

        my $version = _read_os_version("$ZONEINFO_DIR/$VERSION_FILE");
        warn
            "DateTime::TimeZone: no tzdata version in $ZONEINFO_DIR/$VERSION_FILE; "
            . "the OS rules are used without a check of their age.\n"
            if !defined $version && -d $ZONEINFO_DIR;

        return $version_of_folder{$ZONEINFO_DIR} = $version;
    }
}

# The version in the first line of tzdata.zi.
#   input:  a file that starts with "# version 2026f-rearguard"
#   output: '2026f'
sub _read_os_version {
    my ($file) = @_;

    open my $fh, '<', $file or return;
    my $first_line = <$fh>;
    close $fh or return;
    return if !defined $first_line;

    # Take the version and leave out the rest: some distributions add the data form "-rearguard".
    my ($version)
        = $first_line =~ m{\A [#] [ ] version [ ] ([0-9]{4}[a-z]+) \b}x;

    return $version;
}

# The path of the TZif file of a zone name, or undef when the OS has none.
#   input:  'America/Regina'
#   output: '/usr/share/zoneinfo/America/Regina'
sub _tzif_file {
    my ($name) = @_;

    return if $name !~ $ZONE_NAME_RE || $name =~ $NOT_A_ZONE_FOLDER_RE;
    my $file = "$ZONEINFO_DIR/$name";
    return if !-f $file;
    open my $fh, '<:raw', $file or return;
    my $read_ok = read $fh, my $magic, length $TZIF_MAGIC;
    close $fh or return;
    return if !$read_ok || $magic ne $TZIF_MAGIC;

    return $file;
}

# A handle on the content of a TZif file that says "version 3" where the file says "version 2".
#
# zic can write a rule with the hour 25 into a version 2 file: "<+00>0<+01>,0/0,J365/25" is DST for
# the whole year. Tzfile takes this hour only from version 3 and dies for version 2. Version 3 has
# the layout of version 2 and allows more hours in the rule, so each version 2 file is right as
# version 3 too.
#   input:  a file that starts with "TZif2"
#   output: a handle whose content starts with "TZif3"
sub _open_as_version_3 {
    my ($file) = @_;

    open my $fh, '<:raw', $file or die "can't read $file: $!\n";
    my $content = do { local $/ = undef; <$fh> };
    close $fh or die "can't read $file: $!\n";

    # Replace the version "2" of the first header with "3", because Tzfile reads only that one.
    $content =~ s/\A${TZIF_MAGIC}2/${TZIF_MAGIC}3/x;

    open my $content_fh, '<:raw', \$content
        or die "can't read the content of $file: $!\n";

    return $content_fh;
}

# The local range cache reads internals of this Tzfile version. With another version the zone
# answers through Tzfile alone: slower, but right.
my $CACHE_IS_SAFE = DateTime::TimeZone::Tzfile->VERSION eq '0.011';

my $SECONDS_PER_DAY = 86_400;
my $INFINITY        = 9**9**9;

# Whether a moment is in DST, as 1 or 0. Tzfile returns "" for "no", and the bundled classes and
# their callers use 0.
#   input:  2026-12-14 10:00 UTC in Europe/Prague
#   output: 0
sub is_dst_for_datetime {
    my ( $self, $dt ) = @_;

    return $self->SUPER::is_dst_for_datetime($dt) ? 1 : 0;
}

# Whether the zone has DST changes, as 1 or 0. Tzfile returns undef for "no", and callers compare
# the value of the bundled classes as a number.
#   input:  Asia/Kolkata
#   output: 0
sub has_dst_changes {
    my ($self) = @_;

    return $self->SUPER::has_dst_changes ? 1 : 0;
}

# The offset of a local time. A local time that does not exist (a DST gap) dies with the text of the
# bundled classes, because callers match it to move the time out of the gap.
#
# Tzfile tries each offset of the zone with its own search of the transitions, so a zone with many
# historical offsets costs several searches for each local time. An application often converts many
# local times that are close to each other, so the zone keeps the range of local times of its last
# answer, in which that answer is the only valid offset, and answers from that range without a search.
#   input:  2026-12-14 10:00 local in Europe/Prague
#   output: 3600
sub offset_for_local_datetime {
    my ( $self, $dt ) = @_;

    my ( $local_rdn, $local_sod ) = $dt->local_rd_values;
    $local_sod = $SECONDS_PER_DAY - 1
        if $local_sod >= $SECONDS_PER_DAY;    # a leap second: as Tzfile does
    my $local_seconds = $local_rdn * $SECONDS_PER_DAY + $local_sod;

    my $range = $self->{_last_local_range};
    return $range->{offset}
        if $range
        && $local_seconds >= $range->{start}
        && $local_seconds < $range->{end};

    # local $@ and $SIG{__DIE__}: a valid time must not change $@ of the caller, and a die handler of
    # the caller must see only the final error, as with the bundled classes.
    my ( $offset, $error );
    {
        local $@ = q{};
        $offset = eval {
            local $SIG{__DIE__} = undef;
            $self->SUPER::offset_for_local_datetime($dt);
        };
        $error = $@;
    }
    if ( !defined $offset ) {

        # die, not croak: the text must end as the bundled one, with no " at <file> line <n>".
        # Only a DST gap gets the bundled text. Tzfile also says "does not exist" for a time with no
        # rules in the file ("zone disuse", "missing data"), and that is not a gap to move out of.
        die 'Invalid local time for date in time zone: ' . $self->name . "\n"
            if $error =~ /due[ ]to[ ]offset[ ]change/x;    ## no critic (ErrorHandling::RequireCarping)
        die $error;                                        ## no critic (ErrorHandling::RequireCarping) a rethrow keeps the text of Tzfile
    }

    $self->{_last_local_range}
        = $self->_unique_local_range( $local_seconds - $offset, $offset );
    return $offset;
}

# The range of local times around a UTC time in which the offset of that UTC time is the only valid
# one, or undef when no such range is safe to keep.
#
# Tzfile returns the lowest offset O for which the UTC time "local - O" has the offset O. Take the
# span between two transitions that holds "local - offset". For a lower offset o, "local - o" is
# later than "local - offset" and not later than "local - lowest offset of the zone". While that is
# before the end of the span, "local - o" is in the same span, whose offset is not o, so no lower
# offset is valid and Tzfile gives the same answer. So the range is [start + offset, end + lowest offset).
#   input:  UTC 2026-12-14 09:00 as seconds, offset 3600, in Europe/Prague
#   output: { start => 2026-10-25 01:00 UTC + 3600, end => 2027-03-28 01:00 UTC + 0, offset => 3600 }
sub _unique_local_range {
    my ( $self, $utc_seconds, $offset ) = @_;

    return if !$CACHE_IS_SAFE;

    # These fields are internals of DateTime::TimeZone::Tzfile 0.011:
    # trn_times holds the transitions as [rdn, sod], ascending; obs_types->[i] is the observance
    # between transitions i-1 and i, an [offset, is_dst, name] array or, after the last
    # transition, a DateTime::TimeZone::SystemV rule; offsets holds every offset of the zone, ascending.
    my $transitions = $self->{trn_times};
    my $span_index  = _count_transitions_up_to( $transitions, $utc_seconds );

    return
        if !_span_has_only_offset(
        $self->{obs_types}->[$span_index],
        $offset
        );

    my $start
        = $span_index > 0
        ? _transition_seconds( $transitions->[ $span_index - 1 ] ) + $offset
        : -$INFINITY;
    my $end
        = $span_index < @$transitions
        ? _transition_seconds( $transitions->[$span_index] )
        + $self->{offsets}->[0]
        : $INFINITY;
    return if $end <= $start;

    return { start => $start, end => $end, offset => $offset };
}

# Whether the span of the UTC time of an answer has that offset all the time. A span between two
# transitions has one offset. After the last transition, a rule with no DST changes has one offset,
# as many zones have today (Asia/Kolkata, Europe/Moscow), and Tzfile checked that it gives the offset
# of the answer. A rule with DST changes, or a span with no rules, has no such range.
#   input:  [19800, '', 'IST'] and 19800, or the rule "IST-5:30" and 19800
#   output: true
sub _span_has_only_offset {
    my ( $observance, $offset ) = @_;

    return $observance->[0] == $offset if ref $observance eq 'ARRAY';

    return Scalar::Util::blessed($observance)
        && !$observance->has_dst_changes;
}

# The number of transitions at or before a UTC time, by binary search.
#   input:  transitions at 100 and 200 seconds, UTC time 150
#   output: 1
sub _count_transitions_up_to {
    my ( $transitions, $utc_seconds ) = @_;

    my ( $low, $high ) = ( 0, scalar @$transitions );
    while ( $low < $high ) {
        my $middle = int( ( $low + $high ) / 2 );
        if ( _transition_seconds( $transitions->[$middle] ) <= $utc_seconds )
        {
            $low = $middle + 1;
        }
        else { $high = $middle }
    }

    return $low;
}

# A transition of Tzfile as seconds since the start of the Rata Die count.
#   input:  [739599, 3600]
#   output: 63901353600
sub _transition_seconds {
    my ($transition) = @_;

    return $transition->[0] * $SECONDS_PER_DAY + $transition->[1];
}

1;
