require "./spec_helper"

private alias A = Garnet::Animation

private def driver_clip
  A::PropertyClip.new("wind", 1.0, tracks: [A::PropertyTrack.new("wind.speed", [
    A::PropertyKeyframe.new(0.0, [0.0]), A::PropertyKeyframe.new(1.0, [1.0]),
  ])])
end

describe A::PropertyClip do
  it "samples chained and shared property links in dependency order, retaining frame rate" do
    clip = driver_clip.with(frame_rate: 12.0, links: [
      A::PropertyLink.new("lamp.power", "child/lamp.power", -1.0, 1.0),
      A::PropertyLink.new("wind.speed", "lamp.power", 2.0),
      A::PropertyLink.new("wind.speed", "sail.turn", 90.0),
    ])
    restored = A::PropertyClip.from_json(clip.to_json)
    restored.frame_rate.should eq(12.0)
    restored.sample(0.25)["child/lamp.power"].should eq([0.5])
    restored.sample(0.25)["sail.turn"].should eq([22.5])
    restored.sample(1.0, wrap: false)["sail.turn"].should eq([90.0])
    restored.sample(1.0)["sail.turn"].should eq([0.0])
  end

  it "rejects duplicate writers, dangling drivers, cycles and invalid frame rates" do
    expect_raises(ArgumentError) { driver_clip.with(links: [A::PropertyLink.new("wind.speed", "wind.speed")]) }
    expect_raises(ArgumentError) { driver_clip.with(links: [A::PropertyLink.new("missing", "x")]) }
    expect_raises(ArgumentError) { driver_clip.with(links: [A::PropertyLink.new("y", "x"), A::PropertyLink.new("x", "y")]) }
    expect_raises(ArgumentError) { driver_clip.with(frame_rate: 0.0) }
  end

  it "keeps literal property keys discrete and out of numeric blends" do
    track = A::PropertyTrack.new("sprite.sheet", [
      A::PropertyKeyframe.held(0.0, JSON.parse(%("walk"))),
      A::PropertyKeyframe.held(0.5, JSON.parse(%("jump"))),
    ])
    clip = A::PropertyClip.from_json(driver_clip.with(tracks: [track]).to_json)
    clip.sample(0.6).should be_empty
    clip.held_values(0.49)["sprite.sheet"].as_s.should eq("walk")
    clip.held_values(0.5)["sprite.sheet"].as_s.should eq("jump")
  end
end

describe A::GraphEvaluator do
  it "delivers state and clip events in order across wraps without double firing common cues" do
    event = A::ClipEvent.new(0.5, "crest")
    clip = driver_clip.with(events: [event])
    state = A::StateNode.new("bob", A::StateMotion.clip("wind"), [event, A::ClipEvent.new(0.8, "late")])
    graph = A::AnimationGraph.new(layers: [A::GraphLayer.new("base", "bob", [state])])
    player = A::GraphEvaluator.new(graph, clips: {"wind" => clip})
    player.advance(1.6.seconds).map(&.name).should eq(["crest", "late", "crest"])
  end
end

describe A::StateMotion do
  it "preserves sprite phase across directional sheets and auditions a fade without mutating gameplay" do
    motion = A::StateMotion.from_json_any(JSON.parse(%({"type":"blend1d","parameter":"x","blend_mode":"synchronized","samples":[{"threshold":0,"clip":"walk"},{"threshold":1,"clip":"side"}]})))
    copy = A::StateMotion.from_json_any(motion.to_json_any)
    states = [A::StateNode.new("move", copy), A::StateNode.new("jump", A::StateMotion.clip("jump"))]
    rule = A::Transition.new("move", "jump", 0.4)
    graph = A::AnimationGraph.new([A::ParameterDef.new("x", :float)], [A::GraphLayer.new("base", "move", states)])
    player = A::GraphEvaluator.new(graph, {"walk" => 1.0, "side" => 2.0, "jump" => 1.0})
    player.advance(0.5.seconds)
    player.set_float("x", 0.8)
    player.evaluate.first.to_samples.should eq([A::ClipSample.new("side", 1.0, 1_f32, true)])
    preview = player.audition("base", rule, 0.25)
    preview.blend_alpha.should eq(0.25_f32)
    preview.to_samples.first.time.should be_close(0.1, 1e-6)
    player.current_state("base").should eq("move")
    player.state_time("base").should eq(0.5)
  end
end
