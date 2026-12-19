require "./spec_helper"

private alias A = Garnet::Animation

describe A::PropertyLink do
  it "orders and type checks multi-input drivers, including indirect dependencies" do
    keys = [A::PropertyKeyframe.new(0.0, [0.5])]
    track = A::PropertyTrack.new("$storm", keys)
    link = A::PropertyLink.new("$storm", "sky", formula: "v + wind * 2.0", inputs: {"wind" => "$gust"})
    gust = A::PropertyLink.new("$storm", "$gust", scale: 0.25)
    clip = A::PropertyClip.new("weather", 1.0, tracks: [track], links: [link, gust])
    A::PropertyClip.from_json(clip.to_json).sample(0.0)["sky"].should eq([0.75])
    expect_raises(ArgumentError, /Cycle/) { clip.with(links: [link, gust.copy_with(source: "sky")]) }
    expect_raises(ArgumentError, /Formula/) { clip.with(links: [link.copy_with(formula: "v > wind"), gust]) }
  end
end

describe A::AnimationGraph do
  it "reuses a machine, scopes routes and restores deep history with variant motions" do
    motion = A::StateMotion.clip("walk")
    child = A::GraphLayer.new("movement", "slow", [
      A::StateNode.new("slow", motion), A::StateNode.new("fast", A::StateMotion.clip("run"), on_enter: "stride"),
    ], [A::Transition.new(nil, "fast", 0.0)])
    parent = A::StateNode.new("ground", motion, machine: "movement", history: true, on_enter: "land", on_exit: "leave")
    layer = A::GraphLayer.new("base", "ground", [parent, A::StateNode.new("water", motion)], [
      A::Transition.new("ground", "water", 0.0, [A::Condition.new("jump", A::ConditionOp::Trigger)]),
      A::Transition.new("water", "ground", 0.0),
    ])
    graph = A::AnimationGraph.new([A::ParameterDef.new("jump", A::ParameterKind::Trigger)], [layer],
      machines: [child], sets: {"koa" => {"run" => "sprint"}})
    player = A::GraphEvaluator.new(A::AnimationGraph.from_json(graph.to_json), animation_set: "koa")
    player.current_state("base").should eq("ground/slow")
    player.advance(0.seconds).map(&.name).should eq(%w[land stride])
    player.evaluate.first.to_samples.first.clip.should eq("sprint")
    player.fire_trigger("jump")
    player.advance(0.seconds).map(&.name).should eq(["leave"])
    player.current_state("base").should eq("water")
    player.advance(0.seconds).map(&.name).should eq(%w[land stride])
    player.current_state("base").should eq("ground/fast")
    expect_raises(ArgumentError, /Recursive/) do
      A::AnimationGraph.new(machines: [A::GraphLayer.new("movement", "ground", [parent])])
    end
  end
end

describe A::BlendSpace2D do
  it "interpolates locally, projects outside the hull and handles collinear samples" do
    samples = [{0.0, 0.0}, {1.0, 0.0}, {0.0, 1.0}, {1.0, 1.0}].map_with_index { |point, i| A::BlendSample2D.new(i.to_s, point[0], point[1]) }
    space = A::BlendSpace2D.new("x", "y", samples, interpolation: "triangulated", axes: {"x" => A::BlendAxis.new(-1.0, 1.0, 0.25, "m/s")})
    copy = A::BlendSpace2D.from_json_any(space.to_json_any.as_h)
    copy.mesh.try(&.triangles.size).should eq(2)
    copy.axes["x"].unit.should eq("m/s")
    weights = copy.evaluate(0.2, 0.6)
    weights.size.should be <= 3
    weights.sum { |weight| samples[weight.clip.to_i].x * weight.weight }.should be_close(0.2, 1e-5)
    weights.sum { |weight| samples[weight.clip.to_i].y * weight.weight }.should be_close(0.6, 1e-5)
    copy.evaluate(-2.0, 0.5).map(&.weight).should eq([0.5_f32, 0.5_f32])
    line = A::BlendSpace2D.new("x", "y", samples.first(2), interpolation: "triangulated")
    line.evaluate(0.5, 0.0).map(&.weight).should eq([0.5_f32, 0.5_f32])
    params = A::ParameterSet.new
    params.set_float("a", 0.2)
    params.set_float("b", 0.8)
    direct = A::BlendSpace2D.new("x", "y", samples.first(2), interpolation: "direct", weights: %w[a b])
    direct.evaluate(params).map(&.weight).should eq([0.2_f32, 0.8_f32])
    polar = A::BlendSpace2D.new("x", "y", samples, interpolation: "directional")
    polar.evaluate(1.0, 0.1).max_by(&.weight).clip.should eq("1")
  end
end

describe A::ClipEdits do
  it "distributes aligned keys and splices windows and markers without changing the source" do
    keys = [0.0, 0.2, 1.0].map { |time| A::PropertyKeyframe.new(time, [time]) }
    clip = A::PropertyClip.new("jump", 1.0, tracks: %w[x y].map { |path| A::PropertyTrack.new(path, keys) },
      markers: [A::ClipMarker.new(0.6, "apex")], events: [A::ClipEvent.new(0.1, "hit", duration: 0.7)])
    refs = clip.tracks.flat_map { |track| keys.map { |key| A::KeyRef.new(track.path, key.time) } }
    A::ClipEdits.arrange(clip, refs, "distribute").tracks.last.keyframes[1].time.should eq(0.5)
    reversed = A::ClipEdits.arrange(clip, refs, "reverse")
    reversed.tracks.first.keyframes.last.values.should eq([0.0])
    reversed.tracks.first.keyframes[1].time.should eq(0.8)
    A::ClipEdits.transform_values(clip, refs, 2.0, -1.0).tracks.first.keyframes[1].values.should eq([-0.6])
    cut = A::ClipEdits.splice(clip, 0.15, -0.25)
    cut.duration.should eq(0.75)
    cut.markers.first.time.should be_close(0.35, 1e-8)
    cut.events.first.duration.should be_close(0.45, 1e-8)
    cut.tracks.first.keyframes.size.should eq(2)
    clip.tracks.first.keyframes.size.should eq(3)
  end
end

describe A::PropertyClip do
  it "isolates failed expressions and their consumers when a diagnostic sink is provided" do
    track = A::PropertyTrack.new("source", [A::PropertyKeyframe.new(0.0, [0.0])])
    clip = A::PropertyClip.new("test", 1.0, tracks: [track], links: [A::PropertyLink.new("source", "broken", formula: "1.0 / v"), A::PropertyLink.new("broken", "chained")])
    issues = Set(String).new
    clip.sample(0.0, diagnostics: issues).keys.should eq(["source"])
    issues.first.should contain("broken")
  end
end

describe A::SpriteSequence do
  it "slices gutter-separated packed frames and copies sockets independently of region and timing" do
    pixels = Bytes.new(6 * 4 * 4)
    [0, 1, 4, 5, 6, 7, 10, 11, 19].each { |index| pixels[index * 4 + 3] = 255_u8 }
    sequence = A::SpriteSequence.slice("koa", 6, 4, pixels, 10.0)
    sequence.frames.size.should eq(3)
    sequence.frames.last.region.should eq({1 / 6, 0.75, 1 / 6, 0.25})
    sequence.frames[0] = sequence.frames[0].copy_with(anchors: {"hand" => {0.3, 0.7}}, duration: 0.2)
    updated = sequence.propagate(0, "anchors", 0..1)
    updated.frames[1].anchors["hand"].should eq({0.3, 0.7})
    updated.frames[1].duration.should eq(0.1)
    updated.frames.last.anchors.should be_empty
    sequence.frames[1].anchors.should be_empty
    A::SpriteSequence.from_json(updated.to_json).frames.should eq(updated.frames)
    expect_raises(ArgumentError) { A::SpriteSequence.slice("koa", 6, 4, Bytes.new(96), 10.0) }
  end
end

describe "nested transition audition" do
  it "samples the requested phase without entering the parent state" do
    states = %w[walk run].map { |name| A::StateNode.new(name, A::StateMotion.clip(name)) }
    region = A::GraphLayer.new("feet", "walk", states)
    layer = A::GraphLayer.new("body", "idle", [A::StateNode.new("idle", A::StateMotion.clip("idle"))])
    evaluator = A::GraphEvaluator.new(A::AnimationGraph.new(layers: [layer], machines: [region]), clips: {"walk" => A::PropertyClip.new("walk", 2.0)})
    pose = evaluator.audition("feet", A::Transition.new("walk", "run"), 0.0, source_phase: 0.25)
    pose.from_samples.try(&.first.time).should eq(0.5)
    evaluator.current_state("body").should eq("idle")
  end
end

describe A::SpriteSequence do
  it "preserves prop bindings through editing and mirrors offsets around each frame pivot" do
    frame = A::SpriteFrame.new(0, 0.5, {0.25, 0.75}, {"hand" => {0.75, 0.25}})
    sheet = A::SpriteSequence.new("koa", 2, 1, [frame, A::SpriteFrame.new(1, 0.5)],
      {"left" => A::SpriteDirection.new(0, true)}, {"rope" => "hand"})
    sheet.pose(0.0).attachment("rope", 2, 3).should eq({1.0, 1.5})
    sheet.pose(0.5).attachment("rope").should be_nil
    edited = A::SpriteSequence.from_json(sheet.propagate(0, "anchors").to_json)
    edited.pose(0.5, "left").attachment("rope", 2, 3).should eq({-0.5, 2.25})
    edited.attachments["rope"] = "absent"
    expect_raises(ArgumentError, /Missing socket/) { edited.validate }
  end
end
