#!/usr/bin/env perl

use v5.40;
use IO::Async::Loop;
use IO::Async::Timer::Periodic;
use IO::Socket::INET;
use Socket qw(pack_sockaddr_in inet_aton);

my $bpm = shift || 60; # beats per minute

my $ppqn          = 24;                    # pulses per quarter-note
my $tick_interval = 60 / ($bpm * $ppqn);   # ~0.020833s at 120 BPM

my $host = '127.0.0.1';
my $port = 9000;

my $socket = IO::Socket::INET->new(Proto => 'udp')
  or die "Cannot create UDP socket: $!\n";
my $dest = pack_sockaddr_in($port, inet_aton($host));

my $loop = IO::Async::Loop->new;

my $tick = 0;

my $timer = IO::Async::Timer::Periodic->new(
  interval   => $tick_interval,
  reschedule => 'hard',
  on_tick    => sub {
    $socket->send(pack('N', $tick), 0, $dest)
      // warn "send failed: $!\n";
    $tick++;
  },
);

$loop->add($timer);
$timer->start;

say "IO::Async Clock Daemon running at $bpm BPM, sending to $host:$port...";
$loop->run;