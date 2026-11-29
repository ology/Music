#!/usr/bin/env perl

use v5.40;
use IO::Socket::INET;
use IO::Async::Loop;
use IO::Async::Socket;
use MIDI::RtMidi::Util qw(out_port);

my $port_name = shift || die "Usage: $0 midi_port_substring\n";
my $channel   = shift // 0;

my $ppqn = 24; # pulses per quarter-note

my $midi_out = out_port($port_name);

my $loop = IO::Async::Loop->new;

# graceful shutdown
$loop->watch_signal(INT => sub {
    print "\nStopping worker for '$port_name'...\n";
    $midi_out->panic;
    $loop->stop;
});

# pre-create UDP socket sharing port 9000
my $raw_sock = IO::Socket::INET->new(
    LocalAddr => '127.0.0.1',
    LocalPort => 9000,
    Proto     => 'udp',
    ReuseAddr => 1,
    ReusePort => 1,
) or die "Socket error: $!";

my $async_sock = IO::Async::Socket->new(
    handle  => $raw_sock,
    on_recv => sub {
        my ($self, $dgram, $addr) = @_;
        my $tick = unpack('N', $dgram);

        $midi_out->clock; # keep time!

        if ($tick % $ppqn == 0) {
            $midi_out->note_on($channel, 60, 100);
        }
        elsif ($tick % $ppqn == 12) {
            $midi_out->note_off($channel, 60, 0);
        }
    },
);

$loop->add($async_sock);

print "Worker listening on UDP 9000 -> MIDI port matching '$port_name'\n";
$loop->run;
