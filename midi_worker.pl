#!/usr/bin/env perl

use v5.40;
use IO::Socket::INET;
use IO::Async::Loop;
use IO::Async::Socket;
use MIDI::RtMidi::Util qw(out_port);

my $port_name = shift || die "Usage: $0 midi_port_substring [channel] [udp_port]\n";
my $channel   = shift // 0;
my $udp_port  = shift // 9000;

die "Bad UDP port '$udp_port'\n"
  unless $udp_port =~ /\A\d+\z/ && $udp_port > 0 && $udp_port < 65536;

my $ppqn = 24; # pulses per quarter-note

my $midi_out = out_port($port_name);

my $loop = IO::Async::Loop->new;

# graceful shutdown
$loop->watch_signal(INT => sub {
    print "\nStopping worker for '$port_name'...\n";
    $midi_out->panic;
    $loop->stop;
});

my $raw_sock = IO::Socket::INET->new(
    LocalAddr => '127.0.0.1',
    LocalPort => $udp_port,
    Proto     => 'udp',
) or die "Cannot bind UDP port $udp_port: $!\n";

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

print "Worker listening on UDP $udp_port -> MIDI port matching '$port_name', channel $channel\n";
$loop->run;