#!/usr/bin/env perl

# A 16x multi-timbral drum circle, run as a MIDI::ClockDaemon worker.
# Each drummer plays one percussion instrument on its own MIDI channel.
#
# Start the clock first (it sets the tempo), then this worker:
# perl clock-daemon.pl 90
# perl drum-circle-rt-multitimbral.pl --verbose
#
# Examples:
# perl drum-circle-rt-multitimbral.pl --help                  # -? or --man
# perl drum-circle-rt-multitimbral.pl --v --p='SH-4d' --drummers=16 --a=9002
# perl drum-circle-rt-multitimbral.pl --beats=5 --pool='thn tqn ten tsn'
# a second worker needs its own udp port (9000 .. 9015) and, if it shares
# a MIDI port with the first, send_clock should be off for one of them.

use v5.40;
use Data::Dumper::Compact qw(ddc);               # debugging
use Getopt::Long qw(GetOptions);                 # cli processing
use List::Util qw(shuffle);                      # unique drum choices
use MIDI::ClockDaemon ();                        # timing
use MIDI::Drummer::Tiny ();                      # percussion note numbers
use MIDI::Util qw(dura_size midi_dump TICKS);    # handy
use Music::Duration::Partition ();               # rhythmic phrases
use Pod::Usage qw(pod2usage);                    # help

my %opt = (
    addr      => 9000,           # udp port of the clock daemon (9000 .. 9015)
    port      => 'fluidsynth',   # MIDI output name fragment
    drummers  => 4,              # number of drummers (1 .. 16, one per channel)
    extend    => 4,              # bars to play after all drummers have entered
    measures  => 4,              # bars each drummer plays before the next joins
    beats     => 4,              # beats in a drummer's phrase motif (and a bar)
    pool      => 'qn den en sn', # pool of possible phrase durations
    verbose   => 0,
);
GetOptions(\%opt,
    'addr=i',
    'port|p=s',
    'drummers=i',
    'extend=i',
    'measures=i',
    'beats=i',
    'pool=s',
    'verbose|v',
    'help|?',
    'man',
) or pod2usage(2);
pod2usage(1) if $opt{help};
pod2usage(-exitval => 0, -verbose => 2) if $opt{man};

die "--drummers must be 1 .. 16 (one per MIDI channel)\n"
    if $opt{drummers} < 1 || $opt{drummers} > 16;
die "--measures must be at least 1\n" if $opt{measures} < 1;
die "--extend must be at least 1\n"   if $opt{extend}   < 1;
die "--beats must be at least 1\n"    if $opt{beats}    < 1;

# only used for its percussion note numbers: nothing is written
my $kit = MIDI::Drummer::Tiny->new;

# Collect the percussion instruments you wish to hear
my @drums = (
    # $kit->mute_hi_conga, $kit->cabasa, $kit->maracas, $kit->hi_bongo, $kit->mute_triangle, # 5 QUIET ONES
    $kit->low_bongo, $kit->open_hi_conga, $kit->low_conga, $kit->short_guiro, $kit->claves, $kit->hi_wood_block, $kit->low_wood_block, # 7
    $kit->high_agogo, $kit->low_agogo, $kit->tambourine, $kit->cowbell, $kit->open_triangle, # 5
    $kit->vibraslap, $kit->high_timbale, $kit->low_timbale, $kit->mute_cuica, $kit->open_cuica, # 5 (enough for 16 drummers)
    # $kit->hi_tom, $kit->hi_mid_tom, $kit->low_mid_tom, $kit->low_tom, $kit->hi_floor_tom, $kit->low_floor_tom, # 6 drum kit toms
    # $kit->kick, $kit->snare, $kit->open_hh, $kit->pedal_hh, # 4 Western backbeat
);

say 'There are ', scalar(@drums), ' known percussion instruments.';
die "Can't have more drummers ($opt{drummers}) than instruments!\n"
    if $opt{drummers} > @drums;

my $c = MIDI::ClockDaemon->new(
    port_name => $opt{port},
    port_num  => $opt{addr},
    verbose   => $opt{verbose} ? 1 : 0,
);

# a bar is one phrase motif long
my $ppqn          = TICKS;                     # internal ticks per quarter-note = 96
my $clock_divider = $ppqn / 24;                # internal ticks per daemon tick (24 per quarter) = 4
my $bar_ticks     = $opt{beats} * $ppqn;       # ticks in one bar
my $total_bars    = ($opt{drummers} - 1) * $opt{measures} + $opt{extend};
my $end_tick      = $total_bars * $bar_ticks;  # the circle is over here

my @pool = split ' ', $opt{pool};
my $generator = Music::Duration::Partition->new(
    size => $opt{beats},
    pool => \@pool,
);

my $names = midi_dump('notenum2percussion');
my $width = length $opt{drummers};

my %schedule; # tick => [ [ method, @args ], ... ] of MIDI messages to send

# Each drummer gets a unique drum, a motif, and a MIDI channel (0 .. 15).
# Drummer n joins after (n - 1) * measures bars, then plays to the end.
my @picked = (shuffle @drums)[ 0 .. $opt{drummers} - 1 ];
for my $n (1 .. $opt{drummers}) {
    my $channel = $n - 1;
    my $drum    = $picked[$channel];
    my $motif   = $generator->motif;

    # Tell them what they've won!
    printf "%*d. channel %*d %-19s: %s\n",
        $width, $n, $width, $n, $names->{$drum}, join(' ', @$motif);

    for my $bar (($n - 1) * $opt{measures} .. $total_bars - 1) {
        my $tick = $bar * $bar_ticks;
        for my $duration (@$motif) {
            my $length = int(dura_size($duration) * $ppqn + 0.5) || 1;
            # a fluctuating velocity between f and fff
            my $velocity = 96 + int rand 32;
            push    $schedule{$tick}->@*,           [ note_on  => $channel, $drum, $velocity ];
            unshift $schedule{$tick + $length}->@*, [ note_off => $channel, $drum, 0 ]; # offs first
            $tick += $length;
        }
    }
}

my $base;           # daemon tick we joined on, so our counting starts at zero
my $next     = 0;   # next internal tick to process
my $finished = 0;   # has the circle ended?

my $cb = sub ($self, $tick) {
    return if $finished;

    # The daemon ticks at 24 per quarter, but we work at 96. Each daemon
    # tick covers $clock_divider internal ticks. Replay them all (and any
    # from dropped UDP packets) so no scheduled event is skipped.
    $base //= $tick;
    my $target = ($tick - $base + 1) * $clock_divider - 1;

    for my $t ($next .. $target) {
        # send everything scheduled for this tick
        if (my $events = delete $schedule{$t}) {
            for my $event (@$events) {
                my ($method, @args) = @$event;
                $self->midi_out->$method(@args);
            }
        }
        if ($t >= $end_tick) {
            say 'The drum circle is finished.' if $opt{verbose};
            $finished = 1;
            $self->loop->stop;
            last;
        }
    }
    $next = $target + 1 if $target >= $next;
};

$c->invoke_worker($cb); # runs until the circle ends or ^C

# a ^C already panicked the port; this covers the natural ending too
%schedule = ();
$c->midi_out->panic;

__END__

=head1 NAME

drum-circle-rt-multitimbral.pl

=head1 SYNOPSIS

  $ perl drum-circle-rt-multitimbral.pl --help               # -? or --man
  $ perl clock-daemon.pl 90                         # in another terminal
  $ perl drum-circle-rt-multitimbral.pl                      # use defaults
  $ perl drum-circle-rt-multitimbral.pl --drummers=16 --extend=2 --measures=3 --port='SH-4d'
  $ perl drum-circle-rt-multitimbral.pl --beats=5 --pool='thn tqn ten tsn' # 5/4 triplets? YMMV

=head1 DESCRIPTION

This program simulates a "drum circle", which may include friendly
hippies, as a L<MIDI::ClockDaemon> worker. Each drummer plays a single
percussion instrument on its own MIDI channel (drummer 1 on channel 1,
and so on, up to 16), so use a multi-timbral drum synth. The tempo is
set by the clock daemon, not by this program.

=head1 OPTIONS

=over 4

=item B<--addr>

UDP port of the clock daemon (9000 .. 9015).

=item B<--port> (or B<-p>)

Name fragment of the MIDI output.

=item B<--drummers>

Number of drummers, 1 .. 16.

=item B<--measures>

Bars each drummer plays before the next one joins.

=item B<--extend>

Bars to play after all drummers have entered. The circle then ends.

=item B<--beats>

Beats in each phrase motif (and in each bar).

=item B<--pool>

Space-separated pool of possible phrase durations.

=item B<--verbose> (or B<-v>)

Show progress.

=back

=head1 SEE ALSO

The original offline version, which wrote a MIDI file with
L<MIDI::Drummer::Tiny>.

The writeup: L<https://ology.github.io/2020/11/01/imitating-a-drum-circle/>

The Wikipedia entry: L<https://en.wikipedia.org/wiki/Drum_circle>

=head1 AUTHOR

Gene Boggs <gene.boggs@gmail.com>

=head1 COPYRIGHT AND LICENSE

This software is copyright (c) 2020-2024 by Gene Boggs.

This is free software; you can redistribute it and/or modify it under
the same terms as the Perl 5 programming language system itself.

=cut