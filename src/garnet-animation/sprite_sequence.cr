require "json"

module Garnet::Animation
  alias SpritePoint = Tuple(Float64, Float64)
  alias SpriteRect = Tuple(Float64, Float64, Float64, Float64)

  record SpriteFrame, column : Int32, duration : Float64,
    pivot : SpritePoint = {0.5, 1.0},
    anchors : Hash(String, SpritePoint) = {} of String => SpritePoint,
    hitboxes : Hash(String, SpriteRect) = {} of String => SpriteRect do
    include JSON::Serializable

    def validate(columns : Int32)
      raise ArgumentError.new("Invalid sprite column") unless 0 <= column < columns
      raise ArgumentError.new("Invalid frame duration") unless duration.finite? && duration > 0
      raise ArgumentError.new("Invalid pivot") unless pivot.all?(&.finite?)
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
    frame : SpriteFrame, row : Int32, mirror : Bool do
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

    def initialize(@texture, @columns, @rows, @frames, @directions = {} of String => SpriteDirection)
      validate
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
      SpritePose.new(texture, columns, rows, index, frames[index], dir.row, dir.mirror)
    end
  end
end
