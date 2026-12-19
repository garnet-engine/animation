require "json"

module Garnet::Animation
  alias SpritePoint = Tuple(Float64, Float64)
  alias SpriteRect = Tuple(Float64, Float64, Float64, Float64)

  record SpriteCollision, category : String = "interaction", shape : String = "box" do
    include JSON::Serializable

    def validate
      raise ArgumentError.new("Invalid collision category") unless %w[damage interaction vulnerability].includes?(category)
      raise ArgumentError.new("Invalid collision shape") unless %w[box ellipse].includes?(shape)
    end
  end

  record SpriteFrame, column : Int32, duration : Float64,
    pivot : SpritePoint = {0.5, 1.0},
    anchors : Hash(String, SpritePoint) = {} of String => SpritePoint,
    hitboxes : Hash(String, SpriteRect) = {} of String => SpriteRect,
    region : SpriteRect? = nil, collisions : Hash(String, SpriteCollision) = {} of String => SpriteCollision do
    include JSON::Serializable

    private def validate_region
      if rect = region
        x, y, w, h = rect
        unless x >= 0 && y >= 0 && w > 0 && h > 0 && x + w <= 1.0000001 && y + h <= 1.0000001
          raise ArgumentError.new("Invalid sprite region")
        end
      end
    end

    def validate(columns : Int32)
      raise ArgumentError.new("Invalid sprite column") unless 0 <= column < columns
      raise ArgumentError.new("Invalid frame duration") unless duration.finite? && duration > 0
      raise ArgumentError.new("Invalid pivot") unless pivot.all?(&.finite?)
      validate_region
      collisions.each do |name, collision|
        raise ArgumentError.new("Missing hitbox #{name}") unless hitboxes.has_key?(name)
        collision.validate
      end
      anchors.each do |name, point|
        raise ArgumentError.new("Invalid anchor") if name.strip.empty? || !point.all?(&.finite?)
      end
      hitboxes.each do |name, rect|
        raise ArgumentError.new("Invalid hitbox") if name.strip.empty? || !rect.all?(&.finite?) || rect[2] <= 0 || rect[3] <= 0
      end
    end
  end

  record SpriteDirection, row : Int32, mirror : Bool = false do
    include JSON::Serializable
  end

  record SpritePose, texture : String, columns : Int32, rows : Int32, index : Int32,
    frame : SpriteFrame, row : Int32, mirror : Bool,
    attachments : Hash(String, String) = {} of String => String do
    # Targets are stable scene node IDs or endpoints supplied by a game rig.
    def attachment(target : String, width : Number = 1, height : Number = 1) : SpritePoint?
      attachments[target]?.try { |name| socket(name, width, height) }
    end

    def pivot : SpritePoint
      reflect(frame.pivot)
    end

    def anchor(name : String) : SpritePoint?
      frame.anchors[name]?.try { |point| reflect(point) }
    end

    def hitbox(name : String) : SpriteRect?
      rect = frame.hitboxes[name]? || return
      x, y, w, h = rect
      {mirror ? 1.0 - x - w : x, y, w, h}
    end

    # Offset in sprite-local units, positive Y up, relative to the mirrored pivot.
    def socket(name : String, width : Number = 1, height : Number = 1) : SpritePoint?
      point = anchor(name) || return
      {(point[0] - pivot[0]) * width, (pivot[1] - point[1]) * height}
    end

    def contacts(x : Float64, y : Float64, category : String? = nil) : Array(String)
      frame.hitboxes.keys.select do |name|
        collision = frame.collisions.fetch(name, SpriteCollision.new)
        next false if category && collision.category != category
        left, top, width, height = hitbox(name) || next false
        dx = 2 * (x - left) / width - 1
        dy = 2 * (y - top) / height - 1
        collision.shape == "ellipse" ? dx * dx + dy * dy <= 1.0 : dx.abs <= 1 && dy.abs <= 1
      end
    end

    private def reflect(point : SpritePoint) : SpritePoint
      mirror ? {1.0 - point[0], point[1]} : point
    end
  end

  class SpriteSequence
    include JSON::Serializable
    getter texture : String
    getter columns : Int32
    getter rows : Int32
    getter frames : Array(SpriteFrame)
    getter directions : Hash(String, SpriteDirection)

    getter attachments = {} of String => String

    def initialize(@texture, @columns, @rows, @frames, @directions = {} of String => SpriteDirection,
                   @attachments = {} of String => String)
      validate
    end

    # Slice transparent gutters in reading order. Keep connected details within
    # a cell together and leave the source texture untouched.
    def self.slice(texture : String, width : Int32, height : Int32, pixels, fps : Float64, stride : Int32 = width * 4, threshold : UInt8 = 0_u8) : self
      raise ArgumentError.new("Invalid RGBA sheet") unless width > 0 && height > 0 && stride >= width.to_i64 * 4 && pixels.size >= height.to_i64 * stride
      raise ArgumentError.new("Invalid FPS") unless fps.finite? && fps > 0
      rows = Array.new(height) { |y| width.times.any? { |x| pixels[y * stride + x * 4 + 3] > threshold } }
      frames = [] of SpriteFrame
      runs(rows) do |top, bottom|
        columns = Array(Bool).new(width) { |x| (top...bottom).any? { |y| pixels[y * stride + x * 4 + 3] > threshold } }
        runs(columns) do |left, right|
          bounds = {left / width, top / height, (right - left) / width, (bottom - top) / height}
          frames << SpriteFrame.new(0, 1.0 / fps, region: bounds)
        end
      end
      raise ArgumentError.new("No visible frames") if frames.empty?
      new(texture, 1, 1, frames)
    end

    private def self.runs(occupied, &)
      start = nil
      occupied.each_with_index do |visible, index|
        if visible
          start ||= index
        elsif first = start
          yield first, index
          start = nil
        end
      end
      start.try { |first| yield first, occupied.size }
    end

    def propagate(index : Int32, field : String, range : Range(Int32, Int32) = 0...frames.size) : self
      source = frames[index]
      updated = frames.dup
      range.each do |dest|
        frame = frames[dest]
        updated[dest] = case field
                        when "pivot"   then frame.copy_with(pivot: source.pivot)
                        when "anchors" then frame.copy_with(anchors: frame.anchors.merge(source.anchors))
                        when "hitboxes" then frame.copy_with(hitboxes: frame.hitboxes.merge(source.hitboxes),
                          collisions: frame.collisions.reject { |name, _| source.hitboxes.has_key?(name) }.merge(source.collisions))
                        else raise ArgumentError.new("Unknown sprite field")
                        end
      end
      SpriteSequence.new(texture, columns, rows, updated, directions.dup, attachments.dup)
    end

    def self.grid(texture : String, width : Int32, height : Int32, cell_width : Int32, cell_height : Int32, fps : Float64) : self
      unless cell_width > 0 && cell_height > 0 && width % cell_width == 0 && height % cell_height == 0 && fps.finite? && fps > 0
        raise ArgumentError.new("Expected whole sprite cells and positive FPS")
      end
      columns, rows = width // cell_width, height // cell_height
      raise ArgumentError.new("Invalid grid") unless 1 <= columns <= 32 && 1 <= rows <= 32
      directions = {} of String => SpriteDirection
      %w[down up left right].first(rows).each_with_index { |name, row| directions[name] = SpriteDirection.new(row) }
      new(texture, columns, rows, Array.new(columns) { |i| SpriteFrame.new(i, 1.0 / fps) }, directions)
    end

    def validate
      raise ArgumentError.new("Invalid sprite sheet") if texture.strip.empty? || frames.empty? || !(1 <= columns <= 32 && 1 <= rows <= 32)
      frames.each(&.validate(columns))
      attachments.each do |target, anchor|
        raise ArgumentError.new("Missing sprite target") if target.strip.empty?
        raise ArgumentError.new("Missing socket #{anchor} for #{target}") unless frames.any?(&.anchors.has_key?(anchor))
      end
      directions.each do |name, dir|
        raise ArgumentError.new("Invalid direction") if name.strip.empty? || !(0 <= dir.row < rows)
      end
    end

    def duration : Float64
      frames.sum(&.duration)
    end

    def pose(time : Float64, direction : String = "down") : SpritePose
      dir = directions[direction]? || directions["down"]? || SpriteDirection.new(0)
      finish = 0.0
      index = frames.index { |frame| time < (finish += frame.duration) } || frames.size - 1
      SpritePose.new(texture, columns, rows, index, frames[index], dir.row, dir.mirror, attachments)
    end
  end
end
