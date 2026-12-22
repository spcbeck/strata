require "file_utils"
require "luster"
require "./strata/errors"
require "./strata/util"
require "./strata/parallel"
require "./strata/geometry"
require "./strata/cache"
require "./strata/codec/aseprite"
require "./strata/codec/cube_lut"
require "./strata/codec/palette"
require "./strata/codec/fast_png"
require "./strata/vector/slug"
require "./strata/transforms/trim"
require "./strata/transforms/resize"
require "./strata/transforms/lookdev"
require "./strata/transforms/bevel_normal"
require "./strata/transforms/blit"
require "./strata/transforms/slice"
require "./strata/transforms/quantize"
require "./strata/transforms/polygon"
require "./strata/atlas/max_rects"
require "./strata/godot/atlas_emitter"
require "./strata/godot/tileset_emitter"
require "./strata/atlas/packer"
require "./strata/atlas/tileset"
require "./strata/cooker"
require "./strata/godot/import_auditor"
require "./strata/checker"

# Crystal 2D sprite, UI art, and MaxRects texture atlas pipeline library and CLI.
module Strata
  VERSION = "0.8.0"

  alias Severity = Luster::Severity
  alias Target = Luster::Target

  SUPPORTED_OUTPUT_FORMATS = Set{
    Luster::Format::PNG,
    Luster::Format::WebP,
    Luster::Format::JPEG,
    Luster::Format::TGA,
    Luster::Format::KTX2,
    Luster::Format::DDS,
  }

  @@mkdir_mutex = Sync::Mutex.new

  def self.validate_output_format!(format : Luster::Format) : Luster::Format
    unless SUPPORTED_OUTPUT_FORMATS.includes?(format)
      raise ValidationError.new("Unsupported 2D output format '#{format.label}' (expected png, webp, jpg, tga, ktx2, or dds)")
    end
    format
  end

  def self.parse_output_format(str : String) : Luster::Format
    validate_output_format!(Luster::Format.parse(str))
  rescue ex : Luster::Error
    raise ValidationError.new(ex.message || "Unsupported 2D output format '#{str}'")
  end

  def self.parse_target(value : (Target | String)?) : Target?
    case value
    when Target
      value
    when Nil
      nil
    when String
      norm = value.strip.downcase
      return if norm.empty? || norm == "generic"
      Luster::Target.parse(norm)
    end
  rescue ex : Luster::Error
    raise ValidationError.new(ex.message || "Unsupported target '#{value}'")
  end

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

  def self.estimate_vram_bytes(
    width : Int32,
    height : Int32,
    has_alpha : Bool = true,
    vram_format : Luster::VramFormat? = nil,
    mipmaps : Bool = false,
  ) : Int64
    return 0_i64 if width <= 0 || height <= 0
    if vram_format.nil? || vram_format.rgba8?
      if mipmaps
        Luster::VramEstimate.from_dimensions(width, height, has_alpha).rgba8_mipmapped_bytes
      else
        width.to_i64 * height.to_i64 * 4_i64
      end
    elsif mipmaps
      Luster::VramEstimate.from_dimensions(width, height, has_alpha).bytes_for(vram_format)
    else
      blocks_x = ((width + 3) // 4).to_i64
      blocks_y = ((height + 3) // 4).to_i64
      block_bytes = (vram_format.etc2? && !has_alpha) ? 8_i64 : 16_i64
      blocks_x * blocks_y * block_bytes
    end
  end
end
