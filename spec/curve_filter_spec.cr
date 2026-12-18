require "spec"
require "../src/garnet-animation"

private alias CA = Garnet::Animation

describe CA::ClipEdits do
  it "smooths or adds repeatable noise inside a selection without moving its endpoints" do
    keys = [0.0, 3.0, 2.0, 1.0].map_with_index { |value, i| CA::PropertyKeyframe.new(i.to_f, [value]) }
    clip = CA::PropertyClip.new("test", 3.0, tracks: [CA::PropertyTrack.new("x", keys)])
    refs = keys.first(3).map { |key| CA::KeyRef.new("x", key.time) }
    smooth = CA::ClipEdits.filter_keys(clip, refs, "smooth", 1.0)
    smooth.tracks.first.keyframes.map(&.values.first).should eq([0.0, 1.0, 2.0, 1.0])
    noise = CA::ClipEdits.filter_keys(clip, refs, "noise", 0.5, 42)
    noise.to_json.should eq(CA::ClipEdits.filter_keys(clip, refs, "noise", 0.5, 42).to_json)
    noise.to_json.should_not eq(clip.to_json)
    CA::ClipEdits.filter_keys(smooth, refs, "simplify", 0.001).tracks.first.keyframes.size.should eq(3)
    CA::ClipEdits.loop_gaps(clip).should eq(["x"])
    CA::ClipEdits.loop_gaps(CA::ClipEdits.close_loop(clip)).should be_empty
    repeated = CA::ClipEdits.repeat_keys(clip, refs)
    repeated.duration.should be > 4.0
    repeated.tracks.first.keyframes.last.values.should eq([2.0])
  end

  it "bounds reconstruction error across every channel of a densely sampled curve" do
    frames = Array.new(200) { |i| CA::PropertyKeyframe.new(i / 200, [i.to_f, Math.sin(i / 20)]) }
    reduced = CA::PropertyTrack.new("xy", CA::ClipEdits.reduce_linear(frames, 0.01))
    reduced.keyframes.size.should be < 100
    frames.each { |key| reduced.sample(key.time)[1].should be_close(key.values[1], 0.010001) }
  end
end

describe CA::Transition do
  it "retains author order for ties and blocks lower-priority interruptions" do
    states = %w[a b c].map { |name| CA::StateNode.new(name, CA::StateMotion.clip(name)) }
    rules = [CA::Transition.new("a", "b"), CA::Transition.new("a", "c", duration: 0.5, priority: 1, switch_at: 1.0), CA::Transition.new("c", "b")]
    layer = CA::GraphLayer.new("base", "a", states, rules)
    graph = CA::AnimationGraph.from_json(CA::AnimationGraph.new(layers: [layer]).to_json)
    graph.layers.first.route_order.should eq([1, 0, 2])
    evaluator = CA::GraphEvaluator.new(graph, {"a" => 1.0, "b" => 1.0, "c" => 1.0})
    evaluator.advance(0.1.seconds)
    evaluator.evaluate.first.switch_at.should eq(1_f32)
    evaluator.advance(0.2.seconds)
    evaluator.current_state("base").should eq("c")
    evaluator.advance(0.4.seconds)
    evaluator.current_state("base").should eq("b")
    expect_raises(ArgumentError) { CA::Transition.new("a", "b", switch_at: 2.0).validate }
  end
end

describe CA::SpritePose do
  it "mirrors attachment offsets and tests elliptical contacts by category across frames" do
    frame = CA::SpriteFrame.new(0, 0.2,
      anchors: {"hand" => {0.75, 0.25}},
      hitboxes: {"fist" => {0.5, 0.0, 0.5, 0.5}},
      collisions: {"fist" => CA::SpriteCollision.new("damage", "ellipse")})
    sheet = CA::SpriteSequence.new("koa", 2, 1, [frame, CA::SpriteFrame.new(1, 0.3)], {"left" => CA::SpriteDirection.new(0, true)})
    sheet = CA::SpriteSequence.from_json(sheet.propagate(0, "hitboxes").propagate(0, "anchors").to_json)
    sheet.validate
    pose = sheet.pose(0.3, "left")
    pose.socket("hand", 10, 20).should eq({-2.5, 15.0})
    pose.contacts(0.25, 0.25, "damage").should eq(["fist"])
    pose.contacts(0.25, 0.25, "interaction").should be_empty
    pose.contacts(0.01, 0.01).should be_empty
  end
end
