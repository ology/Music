#!/usr/bin/env perl

use v5.40;
use Data::Dumper::Compact qw(ddc);
use MIDI::Util qw(setup_score midi_format);
use Music::Chord::Note ();

my $score = setup_score();

my $mcn = Music::Chord::Note->new;

# 1. Define the 4 chords (Circle of Fifths diatonic subset: I - V - vi - IV)
# my @romans = ('I', 'V', 'vi', 'IV');
my @romans = ('I', 'IV', 'V', 'vi');
# my @chords = ('C', 'G', 'Am', 'F');
my @chords = ('C', 'F', 'G', 'Am');

# 2. Define the base transition weights (for step +0, +1, +2, +3)
#    0.00 = stay, 0.65 = next (+1), 0.25 = skip (+2), 0.10 = back (-1)
my @base_weights = (0.00, 0.10, 0.65, 0.25);

# 3. Build the 4x4 Circulant Transition Matrix dynamically
my $n = scalar @chords;
my @matrix;

for my $row (0 .. $n - 1) {
    for my $col (0 .. $n - 1) {
        # Cyclic right-shift ensures rotational symmetry
        my $shift = ($col - $row) % $n;
        $matrix[$row][$col] = $base_weights[$shift];
    }
}

# Print the Transition Matrix
print "=== 4x4 Symmetrical Circulant Matrix ===\n";
print "      " . join("     ", map { sprintf("%-4s", $_) } @chords) . "\n";
for my $r (0 .. $n - 1) {
    printf("%-4s [ %s ]\n",
        $chords[$r],
        join(", ", map { sprintf("%.2f", $_) } @{$matrix[$r]})
    );
}
print "\n";

# 5. Generate a 16-step cyclic loop starting on I (index 0)
my $steps   = 16;
my $current = 0;
my @progression_chords;
my @progression_roman;

for (1 .. $steps) {
    push @progression_chords, $chords[$current];
    push @progression_roman,  $romans[$current];
    $current = next_chord($current, \@matrix);
}

print "=== Generated 16-Bar Progression ===\n";
print "Chords : " . join(" -> ", @progression_chords) . "\n";
print "Roman  : " . join(" -> ", @progression_roman)  . "\n";

for my $name (@progression_chords) {
    my @chord = $mcn->chord_with_octave($name, 4);
    @chord = midi_format(@chord);
    print "@chord\n";
    $score->n('wn', @chord);
}

$score->write_score('four-chords.mid');

# 4. Function to pick the next state based on matrix row probabilities
sub next_chord ($current_idx, $mat_ref) {
    my $rand_val   = rand();
    my $cumulative = 0.0;

    for my $next_idx (0 .. $n - 1) {
        $cumulative += $mat_ref->[$current_idx][$next_idx];
        return $next_idx if $rand_val <= $cumulative;
    }
    return ($current_idx + 1) % $n; # Fallback
}