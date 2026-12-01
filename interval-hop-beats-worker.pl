#!/usr/bin/env perl

# Multi-timbral generative sequence of tonal phrases and drum beats,
# run as a MIDI::ClockDaemon worker.
#
# Start the clock first (it sets the tempo), then this worker:
# perl clock-daemon.pl 70
# perl interval-hop-beats-worker.pl --verbose
#
# Examples:
# perl interval-hop-beats-worker.pl --verbose --channels='1,2' --port='se-02' --drums='T-8'
# perl interval-hop-beats-worker.pl --v --c=1,2 --p='se-02' --d='T-8'  # same
# 2 of 4 channels at a time, changing the group every 8 bars:
# perl interval-hop-beats-worker.pl --verbose --channels='1,2,3,4' --hunk=2 --effect=8
# a second worker needs its own udp port (9000 .. 9015) and, if it shares
# a MIDI port with the first, send_clock should be off for one of them.

use v5.40;
use Algorithm::Combinatorics qw(combinations);   # channel hunk groups
use Getopt::Long qw(GetOptions);                 # cli processing
use MIDI::ClockDaemon ();                        # timing
use MIDI::Util qw(dura_size remove_notes TICKS); # handy
use Music::Duration::Partition ();               # rhythmic phrases
use Music::Scales qw(get_scale_MIDI);            # pitches
use Music::SimpleDrumMachine ();                 # beats
use Music::VoiceGen ();                          # voices

my %opt = (
    addr     => 9000,         # udp port of the clock daemon (9000 .. 9015)
    drums    => 'fluidsynth', # drum synth name fragment
    alt_chan => 9,            # drum midi channel. -1 means "multi-timbral"
    port     => 'fluidsynth', # tonal synth name fragment
    channels => '1,2',        # distinct midi channels (1 .. 16)
    list     => -1,           # tone patches '1,2,3' list or -1 for none
    octave   => 2,            # 0 .. 9
    num_oct  => 2,            # number of octaves
    scale    => 'major',      # scale name
    tonic    => 'C',          # scale key base note
    groups   => -1,           # ;-separated csv pool of durations per channel or -1 for default
    jumps    => '-3,-2,2,3',  # allowed interval jumps
    hunk     => 2,            # how many channels to play simultaneously
    effect   => 4,            # how many bars to hold a hunk before changing it
    remove   => 0,            # remove 7th degree notes from scales
    fill     => 0,            # rest tonal notes on the fill bar
    verbose  => 0,
);
GetOptions(\%opt,
    'addr=i',
    'drums=s',
    'alt_chan=s',
    'port=s',
    'channels=s',
    'list=s',
    'octave=i',
    'num_oct=i',
    'scale=s',
    'tonic=s',
    'groups=s',
    'jumps=s',
    'hunk=i',
    'effect=i',
    'remove',
    'fill',
    'verbose',
);

# allowed midi channels and program changes
my @channels = map { $_ - 1 } split /\s*,\s*/, $opt{channels};
die "No valid MIDI channels (1 .. 16) given\n" unless @channels;
my @progs = $opt{list} eq '-1' ? () : map { $_ - 1 } split /\s*,\s*/, $opt{list};

# per-channel allowed durations
my %pool;
my @groups = $opt{groups} eq '-1' ? () : split /;/, $opt{groups};
for my $group (@groups) {
    my ($chan, $durations) = split /=/, $group, 2;
    die "channel --groups entries must look like '1=wn,hn;2=qn,en', or -1 for none\n"
        unless defined $durations && $chan =~ /\A\d+\z/ && $chan >= 1;
    $pool{ $chan - 1 } = [ split /\s*,\s*/, $durations ];
}

my @jumps = split /\s*,\s*/, $opt{jumps}; # allowed voice intervals

# a "hunk" is how many channels sound at once. The groups played are the
# combinations of the channels of that size. A hunk is held for
# "effect" bars, then the next variation takes over.
die "--hunk must be at least 1\n"   if $opt{hunk}   < 1;
die "--effect must be at least 1\n" if $opt{effect} < 1;
my $hunk  = $opt{hunk} > @channels ? scalar @channels : $opt{hunk};
my @hunks = combinations(\@channels, $hunk);
say 'Hunk size ', $hunk, ' of ', scalar(@channels), ' channels: ',
    scalar(@hunks), ' combinations, changing every ', $opt{effect}, ' bars'
    if $opt{verbose};

my $c = MIDI::ClockDaemon->new(
    port_name => $opt{port},
    port_num  => $opt{addr},
    verbose   => $opt{verbose} ? 1 : 0,
);

# we are in 4/4 time...
my $ppqn          = TICKS;       # internal ticks per quarter-note = 96
my $clock_divider = $ppqn / 24;  # internal ticks per daemon tick (24 per quarter) = 4
my $phrase_ticks  = 4 * $ppqn;   # a phrase is a whole note = 384 ticks
my $ticks         = 0;           # zero-based internal clock ticks
my $phrase_count  = 0;           # phrases (bars) played

my %schedule; # tick => [ [ method, @args ], ... ] of MIDI messages to send

# one independent voice per channel
my %voice;
for my ($i, $ch) (indexed @channels) {
    my @pitches = map {
        get_scale_MIDI($opt{tonic}, $opt{octave} + $i + $_, $opt{scale})
    } 0 .. $opt{num_oct} - 1;
    @pitches = remove_notes([6,14,21], \@pitches)->@* if $opt{remove};
    $voice{$ch} = Music::VoiceGen->new(
        pitches   => \@pitches,
        intervals => \@jumps,
    );
}

# rhythmic phrase per channel
my %phrase = map {
    $_ => Music::Duration::Partition->new(
        size => 4, # in quarter-notes
        pool => exists $pool{$_} ? $pool{$_} : [qw(wn dhn hn dqn qn den en sn)],
    )
} @channels;

my $dm = Music::SimpleDrumMachine->new(
    port_name => $opt{drums},
    chan      => $opt{alt_chan},
    ppqn      => $ppqn,
    loop      => $c->loop, # share the daemon's loop
    autoplay  => 0,
    virtual   => 0,
    verbose   => $opt{verbose} ? 1 : 0,
);
say "Opened '$opt{drums}' for percussion MIDI output" if $opt{verbose};

# change programs if there are any (midi_out is lazy, and ready now)
if (@progs) {
    for my ($i, $ch) (indexed @channels) {
        $c->midi_out->program_change($ch, $progs[ $i % @progs ]);
    }
}

my $base;      # daemon tick we joined on, so our counting starts at zero
my $next = 0;  # next internal tick to process

my $cb = sub ($self, $tick) {
    # The daemon ticks at 24 per quarter, but we work at 96. Each daemon
    # tick covers $clock_divider internal ticks. Replay them all (and any
    # from dropped UDP packets) so no scheduled event is skipped.
    $base //= $tick;
    my $target = ($tick - $base + 1) * $clock_divider - 1;

    $dm->clock; # one MIDI clock per daemon tick for the drum port

    for my $t ($next .. $target) {
        $ticks = $t;
        process_tick($self->midi_out);
    }
    $next = $target + 1 if $target >= $next;
};

$c->invoke_worker($cb); # runs until ^C (which panics the tonal port)

# the daemon's handler stopped the loop: silence the drums too
silence();

sub process_tick ($midi_out) {
    $dm->tick; # drums

    # a new phrase every whole note, except while the drums fill
    if ($ticks % $phrase_ticks == 0) {
        my $phrase = $phrase_count++;
        if ($opt{fill} && fill_bar($phrase)) {
            say "$phrase. Resting for the drum fill" if $opt{verbose};
        }
        else {
            trigger_notes($phrase);
        }
    }

    # send everything scheduled for this tick
    if (my $events = delete $schedule{$ticks}) {
        for my $event (@$events) {
            my ($method, @args) = @$event;
            $midi_out->$method(@args);
        }
    }
}

# schedule a phrase for each channel in the current hunk (variation)
sub trigger_notes ($phrase) {
    # the hunk only changes every "effect" bars
    my $index = int($phrase / $opt{effect}) % @hunks;
    my $group = $hunks[$index];

    state $announced = -1;
    if ($opt{verbose} && $announced != $index) {
        say "New hunk: ", join(',', map { $_ + 1 } @$group);
        $announced = $index;
    }

    for my $ch (@$group) {
        my $motif = $phrase{$ch}->motif;
        my $tick  = $ticks;
        for my $duration (@$motif) {
            my $note   = $voice{$ch}->rand;
            my $length = int(dura_size($duration) * $ppqn + 0.5) || 1;
            push    $schedule{$tick}->@*,           [ note_on  => $ch, $note, $dm->velocity ];
            unshift $schedule{$tick + $length}->@*, [ note_off => $ch, $note, 0 ]; # offs first
            $tick += $length;
        }
        say "$phrase. Channel $ch: ", join(' ', @$motif) if $opt{verbose};
    }
}

sub silence {
    %schedule = ();
    $dm->stop;
}

# The drum machine fills on the last bar of each of its phrases (only
# when filling is on and a phrase is longer than one bar).
sub fill_bar ($phrase) {
    return $dm->filling && $dm->bars > 1 && $phrase % $dm->bars == $dm->bars - 1;
}