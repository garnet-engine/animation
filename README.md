# Garnet Animation

`garnet-animation` provides renderer-independent, explicit-time animation.
Tracks are immutable functions of time. Everything is pull-based: a
`Timeline` holds its time as a plain value with a `revision` counter, and
anything derived from it resamples only when that revision changes.

```crystal
require "garnet-animation"

timeline = Garnet::Animation::Timeline.new(1.second)
track = Garnet::Animation::Track(Float32).new([
  Garnet::Animation::Keyframe.new(
    0.seconds,
    0_f32,
    Garnet::Animation::CubicBezier.new(0.42, 0.0, 0.58, 1.0)
  ),
  Garnet::Animation::Keyframe.new(1.second, 100_f32),
]) { |from, to, amount| from + (to - from) * amount }

x = track.bind(timeline)
timeline.seek(500.milliseconds)
puts x.value
```

Tracks clamp outside their keyframe range and support linear, hold, and cubic
Bezier timing. Callers provide interpolation, keeping the core useful for any
value type without depending on graphics or math shards. `Tracks.float32` and
`Tracks.float64` provide the common scalar interpolation forms.
`Track#bind(timeline)` returns a `Binding(T)` whose `value` resamples the track
when the timeline's `revision` moved, and whose own `revision` increments when
the sampled value changes.

`Tween(T)` is an owner-driven automation that holds its sampled `value`, with
a `revision` that increments when the value changes. It owns elapsed time but no
clock or update loop; game code, an ECS system, or a timeline advances it
explicitly. Seeking and resetting produce the same result for the same time.

`Timeline` owns an explicit `time` and supports once, loop, and ping-pong
playback. It advances only when its owner calls `advance`; seeking is
deterministic and does not depend on wall-clock time. Construct a timeline with
an `Automation`, or call `attach`, to seek it every time the timeline moves.

`Sequence`, `Parallel`, and finite `Repeat` compose any `Automation`, including
tweens and other groups. Seeking a group updates every affected automation
before it returns, so readers never see a partially evaluated pose.

Use `EventTrack(T)` for typed markers such as sound cues or gameplay events.
`timeline.advance(delta, markers)` updates the timeline and returns crossed
markers in playback order, including wraps and ping-pong turns. The interval
excludes its starting endpoint and includes its ending endpoint. `seek` and
`reset` change the playhead without dispatching markers. Systems with their own
playhead can call `EventTrack#crossed` with unwrapped time directly.

## Easing and interpolation helpers

`Ease` names the standard curves: `Linear`, `Step`, the `In`/`Out`/`InOut`
variants of `Sine`, `Quad`, `Cubic`, `Quart`, `Quint`, `Expo`, `Circ`, `Back`,
`Elastic` and `Bounce`, plus `Smoothstep` and `Smootherstep`. Symbols autocast,
so APIs accept `ease: :out_cubic`. `Ease#apply(amount)` evaluates a curve, and
`Ease#easing` returns a shared `Easing` for keyframes:

```crystal
Garnet::Animation::Ease::OutCubic.apply(0.5) # => 0.875
Garnet::Animation::Keyframe.new(0.seconds, 0_f32, Garnet::Animation::Ease::InOutSine.easing)
```

`Animation.lerp(from, to, amount)` interpolates floats, integers (rounded),
types with `slerp` (quaternions), types with `lerp(other, Float32)` (such as
`Garnet::Color`) and types with `+`, `-` and `* Float32` (math vectors).
`Tracks.lerp(keyframes)` builds a track for any of them. `inverse_lerp`,
`remap`, `smoothstep` and `smootherstep` replace hand-written helpers:

```crystal
Garnet::Animation.smoothstep(0, 10, 5)            # => 0.5
Garnet::Animation.remap(5, 0, 10, 100, 200)       # => 150.0
```

`ValueTween(T)` is a tween that passes each sample to a block instead of
holding it, so a `Timeline`, `Sequence` or `Parallel` can drive plain
objects. For ECS components, use the tweens in `garnet-ecs/gameplay`.

## Curves with weighted tangents

`Curve` is a scalar curve in absolute time and value units, for curve
editors and authored channels. Each `CurveKey` picks its interpolation to
the next key (`Constant`, `Linear` or `Bezier`) and a `TangentMode`:

- `Auto`: Catmull-Rom slopes, flat at the ends and at local extremes, and
  limited so a segment never overshoots its keys;
- `Flat`: zero slope;
- `Linear`: slopes that point at the neighbouring keys;
- `Aligned` and `Free`: the stored `in_slope` and `out_slope` (editors keep
  aligned slopes equal; free tangents are "broken").

Tangents are weighted: `in_weight` and `out_weight` (`0..1`, default `1/3`)
set how far each handle reaches as a fraction of its segment, so handles can
be lengthened as well as rotated.

```crystal
curve = Garnet::Animation::Curve.new([
  Garnet::Animation::CurveKey.new(0.0, 0.0),
  Garnet::Animation::CurveKey.new(1.0, 10.0, tangent_mode: :flat),
  Garnet::Animation::CurveKey.new(2.0, 4.0, :constant),
])
curve.sample(0.5)       # eased toward 10
curve.out_handle(0)     # => {time, value} of the first key's out handle
curve.value_range       # => {min, max}, including Bezier overshoot
```

`Curve#to_json_any` and `Curve.from_json_any` read and write an array of keys.

## Property clips and animation graphs

`PropertyClip` is the standalone JSON-serializable curve format (`.anim.json`):
named numeric/vector tracks with linear, hold, cubic Bezier, or named `Ease`
interpolation, plus `ClipEvent` markers queried across playhead intervals and
named `ClipMarker`s (`"markers"`) that never fire (`#marker_time("apex")`).

A keyframe with `"easing": "curve"` interpolates each value component as a
`Curve` segment, with one `KeyTangent` per component in `"tangents"` (a
`TangentMode` plus stored slopes and weights; `Auto` when left out). This is
the model curve editors key in, and the runtime samples it exactly as the
editor draws it. `PropertyTrack#channel(component)` reads any track as a
scalar `Curve`: curve segments exactly, `"bezier"` controls exactly, and
named eases as the Bezier with their end slopes.

```json
{"time": 0.5, "values": [1.0, 2.0], "easing": "curve",
 "tangents": [{"mode": "auto"}, {"mode": "free", "in_slope": 0.0, "out_slope": 4.0}]}
```

`ClipEdits` holds the keyframe edits editors and document operations share,
each returning a new clip and raising `ArgumentError` when it can't apply:
`set_keyframe`, `remove_keys`, `move_keys` (a moved key replaces one it
lands on), `scale_keys`, `set_easing`, `set_tangents` (named-ease keys
become curve keys with the same shape), and `copy_keys` / `paste_keys`
(clipboard JSON with relative times). Keys are named by `KeyRef` (track
path and time).

`AnimationGraph` and `GraphEvaluator` provide a renderer-independent,
multi-layer animation state machine (`.animgraph.json`) with:

- Typed parameters (`float`, `bool`, `int`, auto-consuming `trigger`);
- Single-clip states, `BlendSpace1D`, and `BlendSpace2D` freeform directional blending;
- Conditional and exit-time transitions with timed crossfades;
- Per-layer weights, additive flags, `BoneMask` weights, and deterministic `FiredEvent` emission;
- Optional state `position`s for graph editors, and `GraphEvaluator#outgoing_state` /
  `#transition_progress` for live debugging.

### Shared values, held keys and graph previews

A clip can supply an optional `frame_rate` (1–1000, default 30) for editor
stepping. Time is still stored in seconds. Key one numeric track and derive
other paths in the same sample with a clip-level `links` array, for example
`[{"source":"lamp.power","target":"shade.glow","scale":0.5,"offset":0.1}]`.
Each channel computes source × scale + offset. A source may fan out or be
another link. Loading rejects cycles, missing sources and duplicate writers.
Remove dependent links before deleting their source.

Use `PropertyKeyframe.held(time, value)` for a nonnumeric JSON value such as
a sprite sheet reference. A whole track must use held keys. Read those via
`held_values(time)` separately from numeric `sample(time)`. Pass `wrap: false`
to inspect a loop's final key. New fields are optional when reading old clips.

Pass `clips:` to GraphEvaluator to supply durations and events. The current
state's strongest sample contributes its cues alongside state events. Identical
cues fire once, including across loop boundaries. The outgoing state does
not emit during a fade. Use `audition` to inspect a transition at a fraction
of its duration without advancing playback, firing events or consuming triggers.

Blend motions default to continuous weights. Set `blend_mode` to `discrete`
to select the strongest sample at elapsed time or `synchronized` to keep
the same cycle fraction across clips with different lengths, using the
first sample as the cycle duration.

### Sprite clips and shared controls

Use `SpriteSequence.grid(texture, width, height, cell_width, cell_height, fps)`
to slice a regular sheet into columns. Replace frames to adjust durations,
column order, pivot, named anchor points or named hit rectangles. Coordinates
are fractions of a cell measured from its top left. Direction names select a row
and optional horizontal reflection. Pass the sequence as `sprite:` to
`PropertyClip` and call `sprite_pose(time, direction)` for the reflected pose.
The clip controls looping and holds the last cell when its timeline is longer.

Numeric links optionally extract a zero-based channel, sample a response
curve, multiply, add and clamp, in that order. A path such as `$wind` can
serve as an independent driver. Pass transient source values to
`sample(time, overrides: ...)` to audition edits through the same link graph.

### Controllers and diagnostics

A float parameter's `half_life` sets smoothing in seconds via
`GraphEvaluator#set_float`. A positive `period` wraps directional blend
axes and makes smoothing take the shortest path. Zero disables each option.
Transitions support a fractional destination `offset`, `sync_phase`,
`easing` and `interruptible`. Supply `overrides: {"walk" => "walk_heavy"}`
to the evaluator to replace a motion slot for one actor, including its events
and duration. `GraphLayer#unreachable` reports structurally disconnected states.

Clip events accept JSON `data`, a `receiver` label, and a duration in seconds.
Playback reports point cues or begin/end boundaries crossed in (from, to].
State `on_enter` and `on_exit` cue names emit enter and exit phases.
For inspection, `record(120)` retains the last 120 updates in `history`
with pre-consumption parameters, route decisions, events and sampled poses.
Recording is off by default. `record(0)` clears and disables it.

Set a transition's `sync_marker` to a shared contact name. Playback and audition
align the reference clips by normalized distance from that contact, then add
the transition offset. Missing contacts fall back to normalized phase sync.
Recorded frames include per-layer clocks, outgoing states, fade progress and
`advance_ns` (update time excluding pose evaluation and history storage).

### Composing animation

A property link can use a typed numeric formula such as `v + wind * 0.25`.
Here `v` is the source and `inputs: {"wind" => "$gust"}` names another track
or driver. Construction orders the dependencies and checks for cycles.
Pass a diagnostics set to `PropertyClip#sample` to isolate runtime expression
errors. ClipEdits supports arranging selected keys, transforming values and
inserting or cutting time with events and markers.

AnimationGraph accepts reusable GraphLayer definitions in `machines`. A state
references one by name and may enable deep history. Layers and machines need
unique names. Nested state paths use slash separators. Parent transitions
take precedence over local routes. Timed events belong on leaves. Pass a
named `animation_set` to GraphEvaluator to remap clip slots. Explicit overrides
win. Audition accepts an optional source phase and leaves the running state alone.

BlendSpace2D supports cartesian, directional, triangulated and direct
interpolation. Triangles project outlying inputs to the hull. Direct mode
takes one float parameter name per sample. Axis metadata records minimum,
maximum, step and units for editing.

SpriteSequence.slice reads RGBA8 rows, separating frames at transparent
gutters in reading order. A packed frame stores a normalized region in the
original image. Propagate copies pivots, anchors or hitboxes across a frame
range without replacing the timing or region.

### Editing sampled motion

Use `ClipEdits.filter_keys(clip, refs, mode, amount, seed: 42)` for smoothing,
seeded noise or simplification (`smooth`, `noise`, `simplify`). Each contiguous
selection keeps its endpoints. Held tracks stay intact. Simplification retains
eased keys and bounds the absolute error of each linear channel at every
original sample. `reduce_linear` provides the same reduction for baked tracks.

`repeat_keys` starts a copy one frame after the selection and extends the clip
as needed. As with paste, destination keys at matching times are replaced.
`loop_gaps` reports value discontinuities and `close_loop` keys matching end
values. These operations return new clips and leave the input unchanged.

Transitions in each region run in descending `priority`, breaking ties by
authored order. A running fade rejects lower-priority interruptions. A locked
fade rejects every interruption. `switch_at` selects the eased blend weight
at which sprites and other held values should change (default 0.5).

Named sprite anchors double as sockets. `pose.socket("hand", width, height)`
returns the offset from the pivot with mirroring applied and Y pointing up.
Use `pose.contacts(x, y, "damage")` with normalized image coordinates for
point tests. Each hitbox can be a box or ellipse and carries a damage,
vulnerability or interaction category. Existing rectangles default to interaction.

Sprite sequences can bind stable target IDs to named frame anchors in
`attachments`, e.g. `{"rope":"hand"}`. Sample `pose.attachment("rope", width, height)`
for a mirrored, pivot-relative offset in local units. A missing anchor on
one frame releases that target for the frame. Validation rejects bindings
that never resolve on the sheet. Legacy sheets have no attachments.
