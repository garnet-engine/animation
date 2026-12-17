require "./spec_helper"

private alias A = Garnet::Animation

describe A::SpriteSequence do
  it "slices directional sheets and keeps per-frame timing, pivots, anchors and hitboxes" do
    sequence = A::SpriteSequence.grid("koa", 64, 32, 16, 16, 10.0)
    sequence.frames.size.should eq(4)
    sequence.frames[1] = A::SpriteFrame.new(3, 0.3, anchors: {"hand" => {0.2, 0.4}}, hitboxes: {"torso" => {0.2, 0.1, 0.4, 0.6}})
    sequence.directions["left"] = A::SpriteDirection.new(1, true)
    clip = A::PropertyClip.new("walk", 0.6, sprite: sequence)
    copy = A::PropertyClip.from_json(clip.to_json)
    pose = copy.sprite_pose(0.31, "left") || fail "no sprite"
    pose.frame.column.should eq(3)
    pose.index.should eq(1)
    pose.row.should eq(1)
    pose.anchor("hand").should eq({0.8, 0.4})
    (pose.hitbox("torso") || fail "missing hitbox")[0].should be_close(0.4, 1e-8)
    copy.sprite_pose(0.6, wrap: false).try(&.index).should eq(3)
    copy.sprite_pose(0.6).try(&.index).should eq(0)
    expect_raises(ArgumentError) { A::SpriteSequence.grid("koa", 63, 32, 16, 16, 8.0) }
  end
end

describe A::PropertyLink do
  it "routes an individual driver channel through a clamped curve and a fan-out" do
    curve = A::Curve.new([A::CurveKey.new(0.0, 0.0), A::CurveKey.new(1.0, 4.0)])
    clip = A::PropertyClip.new("storm", 1.0, tracks: [
      A::PropertyTrack.new("$storm", [A::PropertyKeyframe.new(0.0, [0.0, 2.0])]),
    ], links: [
      A::PropertyLink.new("$storm", "sail/boat.flap", channel: 1, response: curve, maximum: 3.0),
      A::PropertyLink.new("sail/boat.flap", "wind.gain", 0.5),
    ])
    copy = A::PropertyClip.from_json(clip.to_json)
    copy.sample(0.0)["wind.gain"].should eq([1.5])
    copy.sample(0.0, overrides: {"$storm" => [1.0, 0.0]})["wind.gain"].should eq([0.0])
    expect_raises(ArgumentError) { clip.with(links: [A::PropertyLink.new("$storm", "bad", channel: 2)]) }
  end
end

describe A::GraphEvaluator do
  it "auditions the same offset and eased transition as playback, retaining decision history" do
    rule = A::Transition.new("idle", "run", 1.0, [A::Condition.new("go", A::ConditionOp::Trigger)],
      offset: 0.25, easing: "ease_in", interruptible: false)
    layer = A::GraphLayer.new("base", "idle", %w[idle run unused].map { |id| A::StateNode.new(id, A::StateMotion.clip(id)) },
      [rule, A::Transition.new("run", "idle")])
    graph = A::AnimationGraph.new([A::ParameterDef.new("go", A::ParameterKind::Trigger)], [layer])
    copy = A::AnimationGraph.from_json(graph.to_json)
    copy.layers.first.unreachable.should eq(["unused"])
    eval = A::GraphEvaluator.new(copy, {"sprint" => 2.0}, overrides: {"run" => "sprint"})
    eval.record(2)
    eval.advance(0.seconds)
    eval.history.last.decisions.first.reason.should contain("go")
    eval.fire_trigger("go")
    eval.advance(0.seconds)
    eval.advance(0.25.seconds)
    eval.history.size.should eq(2)
    eval.history.first.decisions.first.taken?.should be_true
    eval.history.last.decisions.first.reason.should contain("locked")
    actual = eval.evaluate.first
    actual.to_samples.first.clip.should eq("sprint")
    actual.to_samples.first.time.should eq(0.75)
    actual.blend_alpha.should be < 0.25_f32
    actual.should eq(eval.audition("base", copy.layers.first.transitions.first, 0.25))
  end
end

describe A::ClipEvent do
  it "delivers typed interval boundaries and state lifecycle cues in order" do
    data = JSON.parse(%({"strength":3}))
    window = A::ClipEvent.new(0.1, "contact", data: data, duration: 0.2, receiver: "feet")
    clip = A::PropertyClip.from_json(A::PropertyClip.new("step", 1.0, events: [window]).to_json)
    clip.crossed_events(0.0, 0.5).map(&.phase).should eq(%w[begin end])
    states = [
      A::StateNode.new("move", A::StateMotion.clip("step"), on_exit: "stop"),
      A::StateNode.new("idle", A::StateMotion.clip("wait"), on_enter: "rest"),
    ]
    graph = A::AnimationGraph.new([] of A::ParameterDef, [A::GraphLayer.new("base", "move", states, [A::Transition.new("move", "idle")])])
    eval = A::GraphEvaluator.new(A::AnimationGraph.from_json(graph.to_json), clips: {"step" => clip})
    events = eval.advance(0.5.seconds)
    events.map(&.phase).should eq(%w[begin end exit enter])
    events.first.data.should eq(data)
    events.first.receiver.should eq("feet")
    expect_raises(ArgumentError) { clip.with(duration: 0.2) }
  end
end

describe A::ParameterDef do
  it "smooths heading through the seam and blends the last and first direction" do
    heading = A::ParameterDef.new("yaw", A::ParameterKind::Float, 350.0, half_life: 0.1, period: 360.0)
    space = A::BlendSpace1D.new("yaw", [A::BlendSample1D.new("east", 45.0), A::BlendSample1D.new("west", 315.0)])
    state = A::StateNode.new("walk", A::StateMotion.new(blend1d: space))
    graph = A::AnimationGraph.new([heading], [A::GraphLayer.new("base", "walk", [state])])
    eval = A::GraphEvaluator.new(A::AnimationGraph.from_json(graph.to_json))
    eval.set_float("yaw", 10.0)
    eval.advance(0.1.seconds)
    eval.parameters.float("yaw").should eq(0.0)
    eval.evaluate.first.to_samples.map(&.weight).should eq([0.5_f32, 0.5_f32])
  end
end

describe A::GraphEvaluator do
  it "aligns contacts across unequal overridden clips in playback and audition and freezes trace clocks" do
    rule = A::Transition.new("walk", "run", 1.0, has_exit_time: true, exit_time: 0.25, sync_marker: "foot")
    layer = A::GraphLayer.new("base", "walk", %w[walk run].map { |id| A::StateNode.new(id, A::StateMotion.clip(id)) }, [rule])
    graph = A::AnimationGraph.from_json(A::AnimationGraph.new([] of A::ParameterDef, [layer]).to_json)
    clips = {"walk" => A::PropertyClip.new("walk", 2.0, markers: [A::ClipMarker.new(0.5, "foot")]),
             "fast" => A::PropertyClip.new("fast", 1.0, markers: [A::ClipMarker.new(0.75, "foot")])}
    player = A::GraphEvaluator.new(graph, clips: clips, overrides: {"run" => "fast"})
    player.record(3)
    player.audition("base", graph.layers.first.transitions.first, 0.0).to_samples.first.time.should eq(0.75)
    player.advance(0.5.seconds)
    player.advance(1.second)
    clock = player.history.first.clocks["base"]
    clock.elapsed.should eq(0.75)
    clock.normalized.should eq(0.75)
    clock.outgoing.should eq("walk")
    clock.progress.should eq(0.0)
    player.history.first.advance_ns.should be >= 0
  end
end
