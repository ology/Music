#!/usr/bin/env perl
use v5.40;
use HTTP::Tiny ();
use JSON::MaybeXS qw(decode_json encode_json);

my $api_key = $ENV{OPENAI_API_KEY}
  or die "Error: Please set the OPENAI_API_KEY environment variable.\n";

print "Enter a mood, genre, or theme for your playlist: ";
chomp(my $vibe = <STDIN>);
die "Vibe cannot be empty.\n" if $vibe eq '';

print "How many songs would you like? (default 10): ";
chomp(my $count = <STDIN>);
$count = 10 unless $count =~ /^\d+$/ && $count > 0;

my $http = HTTP::Tiny->new(timeout => 30);
my $url  = "https://api.openai.com/v1/chat/completions";

my $system_prompt = <<'END_PROMPT';
You are an expert music curator. Generate a playlist based on the user's vibe and song count.
Respond ONLY with a valid JSON object containing a "songs" array. 
Each item in the array must have "artist", "title", and "album" keys.
Do not include markdown formatting, backticks, or extra commentary.
END_PROMPT

my $payload = {
    model => 'gpt-4o-mini',
    response_format => { type => 'json_object' },
    messages => [
        { role => 'system', content => $system_prompt },
        { role => 'user',   content => "Create a $count-song playlist for: $vibe" }
    ],
    temperature => 0.7,
};

my $response = $http->post(
    $url,
    {
        headers => {
            'Content-Type'  => 'application/json',
            'Authorization' => "Bearer $api_key",
        },
        content => encode_json($payload),
    }
);

# 4. Handle API Errors
unless ($response->{success}) {
    die "API Request Failed: $response->{status} $response->{reason}\n$response->{content}\n";
}

# 5. Parse the JSON response
my $data         = decode_json($response->{content});
my $raw_json_str = $data->{choices}[0]{message}{content};
my $playlist     = decode_json($raw_json_str);

if ($@ || ref($playlist->{songs}) ne 'ARRAY') {
    die "Failed to parse playlist JSON:\n$raw_json_str\n";
}

# 6. Display the playlist and export to .m3u
my $filename = lc($vibe);
$filename =~ s/[^a-z0-9]+/_/g;
$filename =~ s/^_|_$//g;
$filename = ($filename || 'custom') . '_playlist.m3u';

my $index = 1;
for my $song (@{$playlist->{songs}}) {
    my $artist = $song->{artist} // 'Unknown Artist';
    my $title  = $song->{title}  // 'Unknown Title';

    my $query = "$artist $title";
    $query =~ s/ /+/g;

    my $yt_url = "https://www.youtube.com/results?search_query=";

    printf "%2d. %s - %s\n\tListen: $yt_url%s\n",
           $index++, $artist, $title, $query;
}