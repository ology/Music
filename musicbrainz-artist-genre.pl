#!/usr/bin/env perl
use v5.40;
use Data::Dumper::Compact qw(ddc);
use WebService::MusicBrainz ();

my $name = shift || 'Gene Boggs';

my $mb = WebService::MusicBrainz->new;

my $results = $mb->search(artist => { artist => $name });

die "Error: $results->{error}\n" if $results->{error};

say ddc $results->{artists}[0]{tags};
