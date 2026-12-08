require "file_utils"
require "luster"
require "./strata/errors"
require "./strata/geometry"
require "./strata/transforms/trim"
require "./strata/transforms/resize"
require "./strata/transforms/blit"
require "./strata/atlas/max_rects"
require "./strata/godot/atlas_emitter"
require "./strata/atlas/packer"
require "./strata/cooker"
require "./strata/godot/import_auditor"
require "./strata/checker"

# Crystal 2D sprite, UI art, and MaxRects texture atlas pipeline library and CLI.
module Strata
  VERSION = "0.1.0"

  @@mkdir_mutex = Mutex.new

  def self.mkdir_p(path : String) : Nil
    return if path.empty? || path == "." || Dir.exists?(path)
    @@mkdir_mutex.synchronize do
      return if Dir.exists?(path)
      FileUtils.mkdir_p(path)
    end
  end

  def self.inspect_file(path : String) : Luster::ImageInfo
    Luster.inspect_file(path)
  rescue ex : Luster::Error
    raise Error.new(ex.message || "Failed to inspect '#{path}'")
  end

  def self.analyze_file(path : String, alpha_threshold : Float32 = 0.0_f32) : SpriteMetrics
    info = inspect_file(path)
    img = Luster.read(path, color_space: Luster::ColorSpace::SRGB)
    Transforms::Trim.analyze(
      img,
      file_size: info.file_size,
      has_alpha_channel: info.has_alpha?,
      alpha_threshold: alpha_threshold
    )
  rescue ex : Luster::Error
    raise Error.new(ex.message || "Failed to analyze '#{path}'")
  end
end
