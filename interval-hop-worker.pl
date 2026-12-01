#!/usr/bin/env perl

# Multi-timbral generative sequence of phrases.

# Examples:
# perl interval-hop.pl --verbose
# perl interval-hop.pl --verbose --channels='0,1' --port=synth
# perl interval-hop.pl --v --c='0,1' --p=synth # <- same

use v5.40;
use Data::Dumper::Compact qw(ddc);    # debugging
use Getopt::Long qw(GetOptions);      # cli processing
use MIDI::ClockDaemon ();             # timing
use MIDI::Util qw(dura_size);         # motif durations
use Music::Duration::Partition ();    # rhythmic phrases
use Music::Scales qw(get_scale_MIDI); # pitches
use Music::VoiceGen ();               # voices!

my %opt = (
    addr     => 9000,        # udp port
    port     => 'nvision',   # required MIDI device name fragment
    channels => '4,5',       # two or more distinct midi channels (1 .. 16)
    octave   => 2,           # 0 .. 9
    num      => 3,           # number of octaves
    scale    => 'major',     # scale name
    tonic    => 'C',         # scale key base note
    jumps    => '-3,-2,2,3', # allowed interval jumps
    bass     => 0,           # are we the bass?
    verbose  => 0,
);
GetOptions(\%opt,
    'addr=i',
    'port=s',
    'channels=s',
    'octave=i',
    'scale=s',
    'tonic=s',
    'jumps=s',
    'bass',
    'verbose',
);

my @channels = split /\s*,\s*/, $opt{channels};
my @jumps    = split /\s*,\s*/, $opt{jumps};
if ($opt{bass}) {
    unshift @jumps, -12;
    push @jumps, 12;
}

my $c = MIDI::ClockDaemon->new(
    port_name => $opt{port},
    port_num  => $opt{addr},
    verbose   => 1,
);

# we are in 4/4 time...
my $ppqn          = $c->ppqn;   # internal ticks per quarter-note
my $clock_divider = $ppqn / 24; # MIDI clock is always 24 per quarter
my $phrase_ticks  = 4 * $ppqn;  # whole note
my $ticks         = 0;          # clock ticks
my $phrase_count  = 0;          # quarter-notes played

my @active;  # { channel => $ch, note => $pitch, off_tick => $when_it_should_stop }
my @pending; # { channel => $ch, note => $pitch, on_tick => $when_it_should_start }

my %voice;
for my ($i, $ch) (indexed @channels) {
    my @pool = map {
        get_scale_MIDI($opt{tonic}, $opt{octave} + $i + $_, $opt{scale})
    } 0 .. $opt{num} - 1;
    $voice{ $ch - 1 } = Music::VoiceGen->new(
        pitches   => \@pool,
        intervals => \@jumps,
    );
}

my %phrase;
for my $ch (@channels) {
    $phrase{ $ch - 1 } = Music::Duration::Partition->new(
        size => 4, # in quarter-notes
        pool => $opt{bass} ? [qw(wn dhn hn qn)] : [qw(wn dhn hn dqn qn den en sn)],
    );
}

my $cb = sub {
    my ($self, $tick) = @_;

    $ticks = $tick * $clock_divider;

    # release any notes whose time is up
    my @still_active;
    for my $note (@active) {
        if ($ticks >= $note->{off_tick}) {
            $self->midi_out->note_off($note->{channel}, $note->{note}, 0);
        }
        else {
            push @still_active, $note;
        }
    }
    @active = @still_active;

    # start a new phrase on every whole-note boundary
    if ($ticks % $phrase_ticks == 0) {
        trigger_notes($phrase_count);
        $phrase_count++;
    }

    # fire any pending notes whose time has come
    my @ready = grep { $ticks >= $_->{on_tick} } @pending;
    @pending  = grep { $ticks <  $_->{on_tick} } @pending;
    for my $p (@ready) {
        $self->midi_out->note_on($p->{channel}, $p->{note}, velocity(-10, 10, 110));
        push @active, {
            channel  => $p->{channel},
            note     => $p->{note},
            off_tick => $p->{off_tick},
        };
    }
};

$c->invoke_worker($cb);

sub trigger_notes ($i) {
    for my $ch (@channels) {
        my $motif   = $phrase{ $ch - 1 }->motif;
        my $on_tick = $ticks;
        for my $duration (@$motif) {
            my $length = int(dura_size($duration) * $ppqn + 0.5) || 1;
            push @pending, {
                channel  => $ch - 1,
                note     => $voice{ $ch - 1 }->rand,
                on_tick  => $on_tick,
                off_tick => $on_tick + $length,
            };
            $on_tick += $length;
        }
        say "$i. Channel $ch: ", join(' ', @$motif) if $opt{verbose};
    }
}

sub velocity ($min, $max, $offset) {
    my $random = $offset + int(rand($max - $min + 1)) + $min;
    return $random;
}