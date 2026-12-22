require "digest/sha256"
require "json"
require "./geometry"
require "./util"

module Strata
  # Content-hash incremental build cache for `strata cook` and `strata pack`.
  module BuildCache
    CACHE_SCHEMA_VERSION = 1

    struct CookEntry
      include JSON::Serializable

      getter version : Int32 = CACHE_SCHEMA_VERSION
      getter signature : String
      getter post_signature : String? = nil
      getter output_path : String
      getter output_hash : String
      getter metrics : SpriteMetrics
      getter? alpha_stripped : Bool = false
      @[JSON::Field(emit_null: false)]
      getter normal_output_path : String? = nil
      @[JSON::Field(emit_null: false)]
      getter normal_output_hash : String? = nil

      def initialize(
        @signature : String,
        @output_path : String,
        @output_hash : String,
        @metrics : SpriteMetrics,
        @post_signature : String? = nil,
        @alpha_stripped : Bool = false,
        @normal_output_path : String? = nil,
        @normal_output_hash : String? = nil,
        @version : Int32 = CACHE_SCHEMA_VERSION,
      )
      end
    end

    struct PackEntry(T)
      include JSON::Serializable

      getter version : Int32 = CACHE_SCHEMA_VERSION
      getter signature : String
      getter outputs : Hash(String, String)
      getter result : T

      def initialize(
        @signature : String,
        @outputs : Hash(String, String),
        @result : T,
        @version : Int32 = CACHE_SCHEMA_VERSION,
      )
      end
    end

    def self.file_sha256(path : String) : String
      Digest::SHA256.new.file(path).final.hexstring
    rescue ex : File::Error
      raise Error.new("Cannot hash '#{path}': #{ex.message}")
    end

    def self.entry_path(cache_dir : String, namespace : String, key : String) : String
      hash = Digest::SHA256.hexdigest("#{namespace}:#{key}")
      File.join(File.expand_path(cache_dir), "#{namespace}_#{hash}.json")
    end

    def self.lookup_cook(cache_dir : String, output_path : String, signature : String) : CookEntry?
      abs_out = File.expand_path(output_path)
      path = entry_path(cache_dir, "cook", abs_out)
      return unless File.file?(path)

      entry = CookEntry.from_json(File.read(path))
      return unless entry.version == CACHE_SCHEMA_VERSION
      sig_matches = (entry.signature == signature) || (entry.post_signature == signature)
      return unless sig_matches
      return unless File.file?(abs_out)
      return unless file_sha256(abs_out) == entry.output_hash
      if npath = entry.normal_output_path
        return unless File.file?(npath)
        return unless file_sha256(npath) == entry.normal_output_hash
      end

      entry
    rescue JSON::ParseException | File::Error | Error
      nil
    end

    def self.store_cook(cache_dir : String, output_path : String, entry : CookEntry) : Nil
      abs_out = File.expand_path(output_path)
      path = entry_path(cache_dir, "cook", abs_out)
      Util.write_text_atomic(path, entry.to_pretty_json)
    end

    def self.lookup_pack(
      cache_dir : String,
      output_dir : String,
      name : String,
      signature : String,
      type : T.class,
    ) : PackEntry(T)? forall T
      key = "#{File.expand_path(output_dir)}::#{name}"
      path = entry_path(cache_dir, "pack", key)
      return unless File.file?(path)

      entry = PackEntry(T).from_json(File.read(path))
      return unless entry.version == CACHE_SCHEMA_VERSION
      return unless entry.signature == signature
      return if entry.outputs.empty?

      entry.outputs.each do |out_path, expected_hash|
        return unless File.file?(out_path)
        return unless file_sha256(out_path) == expected_hash
      end

      entry
    rescue JSON::ParseException | File::Error | Error
      nil
    end

    def self.store_pack(cache_dir : String, output_dir : String, name : String, entry : PackEntry(T)) : Nil forall T
      key = "#{File.expand_path(output_dir)}::#{name}"
      path = entry_path(cache_dir, "pack", key)
      Util.write_text_atomic(path, entry.to_pretty_json)
    end
  end
end
