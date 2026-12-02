#!/usr/bin/env perl

# Expose control change messages.
# Usage:
# perl cc.pl daemon -l http://127.0.0.1:3333 -s nvision

use v5.40;
use Data::Dumper::Compact qw(ddc);
use MIDI::RtMidi::Util qw(out_port output_ports stop_device);
use Mojolicious::Lite -signatures;
use Mojo::Util 'getopt';
use Storable qw(retrieve store);

use constant PATCHES => './cc.dat';
use constant MIDI_DB => 'https://api.midi.guide/v4/devices/';

getopt \@ARGV, ['pass_through'],
  'm|manuf=s' => \my $manuf,
  's|synth=s' => \my $synth;

my ($device, $cc_list, $manufacturers);

END {
  if (defined $device) {
    stop_device($device);
    $device->panic;
  }
}

sub fetch_index () {
  my $res = Mojo::UserAgent->new->get(MIDI_DB)->result;
  die 'Request failed: ' . $res->message . "\n" unless $res->is_success;
  return $res->json->{manufacturers};
}

sub fetch_manufacturers () {
  my $index = fetch_index();
  my @slugs = grep { my $slug = $_; grep { $_->{has_ccs} } values $index->{$slug}{devices}->%* } keys %$index;
  return [ map { [ $_, $index->{$_}{name} ] } sort { lc $index->{$a}{name} cmp lc $index->{$b}{name} } @slugs ];
}

sub find_manufacturer ($synth) {
  my $index = fetch_index();
  for my $slug (sort keys %$index) {
    return $slug if exists $index->{$slug}{devices}{$synth};
  }
  die "No manufacturer found for '$synth'\n";
}

sub fetch_ccs ($manuf, $synth) {
  my $res = Mojo::UserAgent->new->get(MIDI_DB . "$manuf/$synth/")->result;
  die 'Request failed: ' . $res->message . "\n" unless $res->is_success;
  return $res->json->{ccs};
}

sub synth_candidates ($name) {
  $name =~ s/:.*//;
  $name =~ s/\s+\d+$//;
  my $slug = lc $name;
  $slug =~ s/[^a-z0-9]+/-/g;
  $slug =~ s/^-|-$//g;
  my @words = split /-/, $slug;
  return map { join '-', @words[0 .. $_ - 1] } reverse 2 .. @words;
}

get '/' => sub ($c) {
  my $name    = $c->param('device') || '';
  my $patch   = $c->param('patch') || '';
  my $program = $c->param('program') // 0;
  my $devices = output_ports();
  unless (defined $manufacturers) {
    try {
      $manufacturers = fetch_manufacturers();
    }
    catch ($e) {
      $c->log->warn("Manufacturer list failed: $e");
    }
  }
  # say ddc $devices;
  store({}, PATCHES) unless -e PATCHES;
  my $patches = retrieve(PATCHES);
  $patches = [ keys %$patches ];
  $c->render(
    template => 'index',
    devices  => $devices,
    manufacturers => $manufacturers // [],
    manuf    => $manuf // '',
    device   => $name,
    connect  => $device,
    program  => $program,
    patch    => $patch,
    patches  => $patches,
    value    => '-',
    ccs      => $cc_list,
  );
} => 'display';

post '/' => sub ($c) {
  return $c->render(text => 'Not connected', status => 409)
    unless defined $device;
  my $chan = $c->param('channel');
  my $num = $c->param('num');
  my $val = $c->param('val');
  # say "C: $chan, N: $num, V: $val";
  $device->cc($chan, $num, $val);
  $c->rendered(204);
} => 'submit';

post '/connect' => sub ($c) {
  my $name = $c->param('device');
  my $maker = $c->param('manufacturer');
  $manuf = $maker if $maker;
  $device = out_port($name) if $name;
  if ($name && !defined $synth) {
    $cc_list = undef;
    if (defined $manuf) {
      for my $candidate (synth_candidates($name)) {
        try {
          $cc_list = fetch_ccs($manuf, $candidate);
        }
        catch ($e) {
          $cc_list = undef;
        }
        last if defined $cc_list && keys %$cc_list;
      }
      $c->flash(error => "No CCs found for '$name'")
        unless defined $cc_list && keys %$cc_list;
    }
    else {
      $c->flash(error => 'Select a manufacturer to look up CCs');
    }
  }
  $c->redirect_to($c->url_for('display')->query(device => $name));
} => 'connect';

post '/start' => sub ($c) {
  try {
    $device->start if defined $device;
    $c->res->code(200);
    $c->render(text => 'Success');
  }
  catch ($e) {
    $c->res->code(404);
    $c->render(text => "Error: $e");
  }
} => 'start';

post '/stop' => sub ($c) {
  try {
    $device->stop if defined $device;
    $c->res->code(200);
    $c->render(text => 'Success');
  }
  catch ($e) {
    $c->res->code(404);
    $c->render(text => "Error: $e");
  }
} => 'stop';

post '/program' => sub ($c) {
  my $chan = $c->param('channel');
  my $program = $c->param('program');
  try {
    $device->program_change($chan, $program);
    $c->res->code(200);
    $c->render(text => 'Success');
  }
  catch ($e) {
    $c->res->code(404);
    $c->render(text => "Error: $e");
  }
} => 'program';

post '/recall' => sub ($c) {
  my $chan = $c->param('channel');
  my $patch = $c->param('recall');
  my $patches = retrieve(PATCHES);
  try {
    for my $channel (keys $patches->{$patch}->%*) {
      for my $cc (keys $patches->{$patch}{$channel}->%*) {
        $device->cc($channel, $cc, $patches->{$patch}{$channel}{$cc});
      }
    }
    $c->res->code(200);
    $c->render(json => $patches->{$patch}{$chan});
  }
  catch ($e) {
    $c->res->code(404);
    $c->render(json => { error => $e });
  }
} => 'recall';

post '/save' => sub ($c) {
  my $chan = $c->param('channel');
  my $patch = $c->param('patch');
  my $ccs = $c->param('ccs');
  my $patches = retrieve(PATCHES);
  my %cc = map { split /:/, $_, 2 } split(/,\s*/, $ccs);
  %cc = map { $_ => $cc{$_} } grep { $cc{$_} !~ /^-,?$/ } keys %cc;
  $patches->{$patch}{$chan} = { %cc };
  try {
    store($patches, PATCHES);
    $c->res->code(200);
    $c->render(json => { patch => $patch });
  }
  catch ($e) {
    $c->res->code(404);
    $c->render(json => { error => $e });
  }
} => 'save';

post '/delete' => sub ($c) {
  my $patch = $c->param('patch');
  my $patches = retrieve(PATCHES);
  try {
    if (exists $patches->{$patch}) {
      delete $patches->{$patch};
      store($patches, PATCHES);
    }
    $c->res->code(200);
    $c->render(json => { status => 'ok' });
  }
  catch ($e) {
    $c->res->code(404);
    $c->render(json => { error => $e });
  }
} => 'delete';

plugin Config => { file => 'cc.conf' };

if (defined $synth) {
  $manuf //= find_manufacturer($synth);
  $cc_list = fetch_ccs($manuf, $synth);
}

my $log = Mojo::Log->new(
  path  => app->config->{log_path},
  level => app->config->{log_level},
);
app->log($log);

app->start;
__DATA__

@@ index.html.ep
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>CC Tweaker</title>
  <link rel="stylesheet" href="https://cdn.jsdelivr.net/npm/bootstrap@5.3.3/dist/css/bootstrap.min.css">
  <script src="https://cdn.jsdelivr.net/npm/jquery@3.7.0/dist/jquery.min.js"></script>
  <script src="https://cdn.jsdelivr.net/npm/bootstrap@5.3.3/dist/js/bootstrap.bundle.min.js"></script>
  <style>
    body { font-family: sans-serif; }
    .cc-value { display: inline-block; min-width: 2em; text-align: center; font-weight: 600; }
    .ctl-wide { width: 12rem; }
    .knob-card { width: fit-content; max-width: 100%; }
    .knob-cell { width: 6.5rem; }
    .knob-name { line-height: 1.2; word-break: break-word; }
    .knob {
      width: 64px;
      height: 64px;
      margin: 0 auto;
      border-radius: 50%;
      cursor: ns-resize;
      touch-action: none;
      user-select: none;
      -webkit-user-select: none;
    }
    .knob svg { display: block; }
    .knob:focus-visible { outline: 2px solid var(--bs-primary); outline-offset: 2px; }
    .knob-track { fill: none; stroke: var(--bs-border-color); stroke-width: 5; stroke-linecap: round; }
    .knob-arc { fill: none; stroke: var(--bs-primary); stroke-width: 5; stroke-linecap: round; }
    .knob-body { fill: var(--bs-body-bg); stroke: var(--bs-border-color); stroke-width: 1.5; }
    .knob-pointer { stroke: var(--bs-body-color); stroke-width: 3; stroke-linecap: round; }
    .knob.unset .knob-arc { opacity: 0; }
    .knob.unset .knob-pointer { stroke: var(--bs-secondary-color); }
    .status-circle {
      width: 20px;
      height: 20px;
      border-radius: 50%;
      display: inline-block;
    }
    .green-circle { background-color: #4CAF50; }
    .red-circle { background-color: #ca3833; }
  </style>
</head>
<body>
<div class="container py-4">

  <div class="d-flex align-items-center justify-content-between mb-3">
    <h2 class="h4 mb-0">CC Tweaker</h2>
  </div>

  <div class="p-3 mb-4 bg-light border rounded">

    <div class="d-flex flex-wrap align-items-center gap-3 mb-2">

      <form action="<%= url_for('connect') %>" method="post" class="d-flex align-items-center gap-3">
        <div class="d-flex align-items-center gap-2">
          <label class="form-label mb-0 small text-muted text-nowrap">Manufacturer</label>
          <select name="manufacturer" class="form-select form-select-sm ctl-wide">
            <option value="">Select...</option>
% for my $m (@$manufacturers) {
            <option value="<%= $m->[0] %>" <%= $m->[0] eq $manuf ? 'selected' : '' %>><%= $m->[1] %></option>
% }
          </select>
        </div>
        <div class="d-flex align-items-center gap-2">
          <label class="form-label mb-0 small text-muted text-nowrap">Device</label>
          <select name="device" class="form-select form-select-sm ctl-wide">
% for my $d (@$devices) {
            <option value="<%= $d %>" <%= $d eq $device ? 'selected' : '' %>><%= $d %></option>
% }
          </select>
        </div>
        <button type="submit" class="btn btn-primary btn-sm">Connect</button>
% if (defined $connect) {
        <span class="status-circle green-circle" title="Connected"></span>
% } else {
        <span class="status-circle red-circle" title="Disconnected"></span>
% }
      </form>

      <div class="d-flex align-items-center gap-2">
        <label for="channel" class="form-label mb-0 small text-muted text-nowrap">Channel</label>
        <select id="channel" class="form-select form-select-sm w-auto">
% for my $n (0 .. 15) {
          <option value="<%= $n %>"><%= $n + 1 %></option>
% }
        </select>
      </div>

      <div class="d-flex align-items-center gap-2">
        <label for="program" class="form-label mb-0 small text-muted text-nowrap">Program</label>
        <select name="program" id="program" class="form-select form-select-sm w-auto">
          <option value="">Select...</option>
% for my $p (0 .. 239) {
          <option value="<%= $p %>" <%= $p eq $program ? 'selected' : '' %>><%= $p + 1 %></option>
% }
        </select>
      </div>

      <div class="d-flex align-items-center gap-2">
        <label class="form-label mb-0 small text-muted text-nowrap">Sequencer</label>
        <button type="button" id="start" class="btn btn-success btn-sm">Start</button>
        <button type="button" id="stop" class="btn btn-outline-danger btn-sm">Stop</button>
      </div>

    </div>

    <div class="d-flex flex-wrap align-items-center gap-3">

      <div class="d-flex align-items-center gap-2">
        <label for="patch" class="form-label mb-0 small text-muted text-nowrap">Patch</label>
        <input type="number" name="patch" id="patch" class="form-control form-control-sm w-auto" size="10">
        <button type="button" id="save" class="btn btn-primary btn-sm">Save</button>
      </div>

      <div class="d-flex align-items-center gap-2">
        <label for="recall" class="form-label mb-0 small text-muted text-nowrap">Recall</label>
        <select name="recall" id="recall" class="form-select form-select-sm ctl-wide">
          <option value="-">-</option>
% for my $p (sort @$patches) {
          <option value="<%= $p %>" <%= $p eq $patch ? 'selected' : '' %>><%= $p %></option>
% }
        </select>
        <button type="button" id="delete" class="btn btn-outline-danger btn-sm"
                onclick="if(!confirm('Delete patch?')) return false;">Delete</button>
      </div>

    </div>

  </div>

% if (my $error = flash('error')) {
  <div class="alert alert-warning"><%= $error %></div>
% }

  <div class="card knob-card">
    <div class="card-body">
% for my $section (sort keys %$ccs) {
      <h3 class="h6 text-muted mt-3"><%= $section %></h3>
      <div class="d-flex flex-wrap gap-4 mb-3">
%   for my $param (sort { $a->{cc_msb} <=> $b->{cc_msb} } grep { defined $_->{cc_msb} } $ccs->{$section}->@*) {
        <div class="knob-cell text-center">
          <div class="knob" id="knob-<%= $param->{cc_msb} %>" data-num="<%= $param->{cc_msb} %>"
               tabindex="0" role="slider" aria-label="<%= $param->{parameter_name} %>"
               aria-valuemin="0" aria-valuemax="127" aria-valuenow="64"></div>
          <div class="cc-value" id="value-<%= $param->{cc_msb} %>"><%= $value %></div>
          <div class="knob-name small text-muted"><%= $param->{parameter_name} %> (<%= $param->{cc_msb} %>)</div>
        </div>
%   }
      </div>
% }
    </div>
  </div>

</div>

<script>
  var KNOB_MIN = 0, KNOB_MAX = 127, KNOB_UNSET = 64;
  var ANGLE_START = -135, ANGLE_END = 135;

  function polar(angle, r) {
    var a = angle * Math.PI / 180;
    return [32 + r * Math.sin(a), 32 - r * Math.cos(a)];
  }

  function arcPath(from, to, r) {
    var p1 = polar(from, r), p2 = polar(to, r);
    var large = (to - from) > 180 ? 1 : 0;
    return 'M ' + p1[0].toFixed(2) + ' ' + p1[1].toFixed(2)
      + ' A ' + r + ' ' + r + ' 0 ' + large + ' 1 '
      + p2[0].toFixed(2) + ' ' + p2[1].toFixed(2);
  }

  var KNOB_SVG = '<svg viewBox="0 0 64 64" width="64" height="64" aria-hidden="true">'
    + '<path class="knob-track" d="' + arcPath(ANGLE_START, ANGLE_END, 27) + '"/>'
    + '<path class="knob-arc" d=""/>'
    + '<circle class="knob-body" cx="32" cy="32" r="19"/>'
    + '<line class="knob-pointer" x1="32" y1="32" x2="32" y2="32"/>'
    + '</svg>';

  function clamp(v) {
    return Math.max(KNOB_MIN, Math.min(KNOB_MAX, Math.round(v)));
  }

  function drawKnob($k, val) {
    var unset = (val === null);
    var v = unset ? KNOB_UNSET : val;
    var angle = ANGLE_START + (v / KNOB_MAX) * (ANGLE_END - ANGLE_START);
    var p1 = polar(angle, 5), p2 = polar(angle, 16);
    $k.toggleClass('unset', unset);
    $k.find('.knob-arc').attr('d', arcPath(ANGLE_START, angle, 27));
    $k.find('.knob-pointer').attr({ x1: p1[0], y1: p1[1], x2: p2[0], y2: p2[1] });
    $k.attr('aria-valuenow', v);
  }

  // val is a number, or '-' for "not set".
  function setKnob(num, val) {
    var unset = (val === '-' || val === null || val === undefined || val === '');
    var v = unset ? null : clamp(Number(val));
    var $k = $('#knob-' + num);
    $k.data('val', v);
    $('#value-' + num).text(unset ? '-' : v);
    drawKnob($k, v);
  }

  function resetKnobs() {
    $('.knob').each(function() {
      setKnob($(this).data('num'), '-');
    });
  }

  function sendCC(num, val) {
    var chan = $('#channel').val();
    $.ajax({
      url: '<%= url_for("submit") %>' + '?channel=' + chan + '&num=' + num + '&val=' + val,
      type: 'POST',
    });
  }

  $('.knob').each(function() {
    $(this).html(KNOB_SVG);
    setKnob($(this).data('num'), '-');
  });

  // Drag up/down to turn. Hold Shift for fine control.
  var drag = null;
  $('.knob').on('pointerdown', function(e) {
    if (e.button !== 0) return;
    e.preventDefault();
    var cur = $(this).data('val');
    drag = {
      el: this,
      y: e.clientY,
      start: (cur === null ? KNOB_UNSET : cur),
      moved: false
    };
    this.setPointerCapture(e.originalEvent.pointerId);
    this.focus();
  });
  $('.knob').on('pointermove', function(e) {
    if (!drag || drag.el !== this) return;
    var range = e.shiftKey ? 600 : 150;  // pixels for the full 0-127 sweep
    var v = clamp(drag.start + (drag.y - e.clientY) * KNOB_MAX / range);
    if (v !== $(this).data('val')) {
      setKnob($(this).data('num'), v);
      drag.moved = true;
    }
  });
  $('.knob').on('pointerup pointercancel', function(e) {
    if (!drag || drag.el !== this) return;
    var moved = drag.moved;
    drag = null;
    if (moved) sendCC($(this).data('num'), $(this).data('val'));
  });

  // Keyboard: arrows +/-1 (Shift +/-10), PageUp/PageDown +/-10, Home/End.
  $('.knob').on('keydown', function(e) {
    var $k = $(this);
    var cur = $k.data('val');
    var v = (cur === null ? KNOB_UNSET : cur);
    var step = e.shiftKey ? 10 : 1;
    switch (e.key) {
      case 'ArrowUp':
      case 'ArrowRight': v += step; break;
      case 'ArrowDown':
      case 'ArrowLeft':  v -= step; break;
      case 'PageUp':     v += 10; break;
      case 'PageDown':   v -= 10; break;
      case 'Home':       v = KNOB_MIN; break;
      case 'End':        v = KNOB_MAX; break;
      default: return;
    }
    e.preventDefault();
    var num = $k.data('num');
    setKnob(num, v);
    clearTimeout($k.data('timer'));
    $k.data('timer', setTimeout(function() {
      sendCC(num, $k.data('val'));
    }, 200));
  });
  $('#program').change(function(event) {
    var chan = $('#channel').val();
    var program = $('#program').val();
    resetKnobs();
    $.ajax({
      url: '<%= url_for("program") %>' + '?channel=' + chan + '&program=' + program,
      type: 'POST',
    });
  });
  $('#start').click(function(event) {
    $.ajax({
      url: '<%= url_for("start") %>',
      type: 'POST',
    });
  });
  $('#stop').click(function(event) {
    $.ajax({
      url: '<%= url_for("stop") %>',
      type: 'POST',
    });
  });
  $('#channel').change(function(event) {
    var chan = $('#channel').val();
    var patch = $('#recall').val();
    if (patch != '-') {
      $.ajax({
        url: '<%= url_for("recall") %>' + '?channel=' + chan + '&recall=' + patch,
        type: 'POST',
        dataType: 'json',
        success: function(data) {
          resetKnobs();
          $.each(data, function(num, value) {
            setKnob(num, value);
          });
        },
        error: function(err) {
          console.log(err.responseText);
        }
      });
    }
  });
  $('#recall').change(function(event) {
    var chan = $('#channel').val();
    var patch = $('#recall').val();
    console.log(patch);
    if (patch == '-') {
      resetKnobs();
    }
    else {
      $.ajax({
        url: '<%= url_for("recall") %>' + '?channel=' + chan + '&recall=' + patch,
        type: 'POST',
        dataType: 'json',
        success: function(data) {
          resetKnobs();
          $.each(data, function(num, value) {
            setKnob(num, value);
          });
        },
        error: function(err) {
          console.log(err.responseText);
        }
      });
    }
  });
  $('#save').click(function(event) {
    var chan = $('#channel').val();
    var patch = $('#patch').val();
    var ccs = '';
% my $i = 0;
% my @params = sort { $a->{cc_msb} <=> $b->{cc_msb} } grep { defined $_->{cc_msb} } map { $ccs->{$_}->@* } keys %$ccs;
% my $last = $#params;
% for my $param (@params) {
    var value = $('#value-<%= $param->{cc_msb} %>').text();
    ccs = ccs + '<%= $param->{cc_msb} %>:' + value;
%   if ($i < $last) {
      ccs = ccs + ', ';
%   }
%   $i++;
% }
    $.ajax({
      url: '<%= url_for("save") %>' + '?channel=' + chan + '&patch=' + patch + '&ccs=' + ccs,
      type: 'POST',
        dataType: 'json',
        success: function(data) {
          var allValues = $('#recall option').map(function() {
            return $(this).val();
          }).get();
          $.each(data, function(index, value) {
            if (!allValues.includes(value)) {
              $('#recall').append('<option value="' + value + '" selected>' + value + '</option>');
            }
            else {
              $('#recall').val(value);
            }
            $('#patch').val('');
          });
        },
        error: function(err) {
          console.log(err.responseText);
        }
    });
  });
  $('#delete').click(function(event) {
    var patch = $('#recall').val();
    $.ajax({
      url: '<%= url_for("delete") %>' + '?patch=' + patch,
      type: 'POST',
      dataType: 'json',
      success: function(data) {
        $('#recall option:selected').remove();
      },
      error: function(err) {
        console.log(err.responseText);
      }
    });
  });
</script>
</body>
</html>