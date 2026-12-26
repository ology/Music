#!/usr/bin/env perl
use v5.40;
use Data::Dumper::Compact qw(ddc);
use Mojo::UserAgent ();
use Mojo::Util qw(monkey_patch);
use WebService::MusicBrainz ();

my $name     = shift || 'Gene Boggs';
my $attempts = 4;
my $timeout  = 10;

my $ua = Mojo::UserAgent->new(
    connect_timeout => $timeout,
    request_timeout => $timeout,
);

my $results = search_artist($name)->{artists}[0]{tags};
my $tags    = join ', ', map { $_->{name}  } @$results;
say "Tags: $tags";

sub search_artist ($artist) {
    my $mb = WebService::MusicBrainz->new;

    for my $attempt (1 .. $attempts) {
        my ($results, $error);
        try {
            $results = $mb->search(artist => { artist => $artist });
            $error   = $results ? $results->{error} : 'Empty response';
        }
        catch ($e) {
            chomp($error = $e);
        }
        return $results unless $error;

        die "Error: $error\n"
            unless $attempt < $attempts
                && $error =~ /timeout|connect|premature|rate limit|busy|unavailable|empty response/i;

        my $delay = 2 ** ($attempt - 1);
        warn "Attempt $attempt failed, retrying in ${delay}s: $error\n";
        sleep $delay;
    }
}
