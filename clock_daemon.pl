#!/usr/bin/env perl

use v5.40;
use IO::Async::Loop;
use IO::Async::Timer::Periodic;
use IO::Socket::INET;
use Socket qw(pack_sockaddr_in inet_aton);

my $bpm   = shift || 60; # beats per minute
my @ports = @ARGV ? @ARGV : (9000);

for my $p (@ports) {
  die "Bad UDP port '$p'\n" unless $p =~ /\A\d+\z/ && $p > 0 && $p < 65536;
}

my $ppqn          = 24;                    # pulses per quarter-note
my $tick_interval = 60 / ($bpm * $ppqn);   # ~0.020833s at 120 BPM

my $host = '127.0.0.1';

my $socket = IO::Socket::INET->new(Proto => 'udp')
  or die "Cannot create UDP socket: $!\n";
my @dests = map { pack_sockaddr_in($_, inet_aton($host)) } @ports;

my $loop = IO::Async::Loop->new;

my $tick = 0;

my $timer = IO::Async::Timer::Periodic->new(
  interval   => $tick_interval,
  reschedule => 'hard',
  on_tick    => sub {
    my $msg = pack('N', $tick);
    for my $dest (@dests) {
      $socket->send($msg, 0, $dest) // warn "send failed: $!\n";
    }
    $tick++;
  },
);

$loop->add($timer);
$timer->start;

say "IO::Async Clock Daemon running at $bpm BPM, sending to $host ports @ports...";
$loop->run;