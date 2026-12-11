require "file_utils"
require "json"
require "luster"
require "option_parser"
require "process"

struct CorpusStats
  include JSON::Serializable

  property name : String
  property sprite_count : Int32
  property unique_count : Int32
  property raw_pixels : Int64
  property trimmed_all_pixels : Int64
  property trimmed_unique_pixels : Int64
  property input_png_bytes : Int64

  def initialize(
    @name : String,
    @sprite_count : Int32,
    @unique_count : Int32,
    @raw_pixels : Int64,
    @trimmed_all_pixels : Int64,
    @trimmed_unique_pixels : Int64,
    @input_png_bytes : Int64,
  )
  end
end

struct RunStats
  include JSON::Serializable

  property scenario : String
  property corpus : String
  property tool : String
  property language : String
  property runs : Int32
  property median_ms : Float64
  property min_ms : Float64
  property max_ms : Float64
  property mean_ms : Float64
  property peak_rss_mb : Float64
  property pages : Int32
  property total_atlas_px : Int64
  property fill_ratio : Float64
  property output_png_bytes : Int64
  property manifest_entries : Int32
  property notes : String

  def initialize(
    @scenario : String,
    @corpus : String,
    @tool : String,
    @language : String,
    @runs : Int32,
    @median_ms : Float64,
    @min_ms : Float64,
    @max_ms : Float64,
    @mean_ms : Float64,
    @peak_rss_mb : Float64,
    @pages : Int32,
    @total_atlas_px : Int64,
    @fill_ratio : Float64,
    @output_png_bytes : Int64,
    @manifest_entries : Int32,
    @notes : String,
  )
  end
end

struct BenchmarkReport
  include JSON::Serializable

  property generated_at : String
  property host_os : String
  property cpu : String
  property cpu_cores : Int32
  property runs_per_case : Int32
  property corpora : Array(CorpusStats)
  property results : Array(RunStats)

  def initialize(
    @generated_at : String,
    @host_os : String,
    @cpu : String,
    @cpu_cores : Int32,
    @runs_per_case : Int32,
    @corpora : Array(CorpusStats),
    @results : Array(RunStats),
  )
  end
end

module Bench
  CORPUS_SPECS = [
    {name: "small_ui", count: 64, min_dim: 32, max_dim: 128, dup_rate: 0.10, seed: 42},
    {name: "medium_sprites", count: 256, min_dim: 32, max_dim: 256, dup_rate: 0.15, seed: 1042},
    {name: "large_atlas", count: 1000, min_dim: 16, max_dim: 192, dup_rate: 0.15, seed: 2042},
  ]

  def self.generate_corpus(
    fixtures_root : String,
    name : String,
    count : Int32,
    min_dim : Int32,
    max_dim : Int32,
    dup_rate : Float64,
    seed : Int32,
    force_regen : Bool,
  ) : CorpusStats
    dir = File.join(fixtures_root, name)
    meta_path = File.join(dir, ".meta.json")
    if !force_regen && File.file?(meta_path)
      return CorpusStats.from_json(File.read(meta_path))
    end

    FileUtils.rm_rf(dir) if Dir.exists?(dir)
    FileUtils.mkdir_p(dir)

    rng = Random.new(seed)
    dup_count = (count * dup_rate).round.to_i
    unique_count = count - dup_count

    raw_pixels = 0_i64
    trimmed_all_pixels = 0_i64
    trimmed_unique_pixels = 0_i64
    input_png_bytes = 0_i64

    unique_paths = Array(String).new(unique_count)
    unique_raw_px = Array(Int64).new(unique_count)
    unique_trim_px = Array(Int64).new(unique_count)

    span = max_dim - min_dim + 1
    unique_count.times do |i|
      w = min_dim + rng.rand(span)
      h = min_dim + rng.rand(span)
      # Align mostly to multiples of 2 for realistic sprite sizes
      w = (w // 2) * 2
      h = (h // 2) * 2

      # ~20-30% transparent border margins to exercise trimming
      margin_l = Math.max(2, (w * (0.10 + rng.rand * 0.08)).to_i)
      margin_r = Math.max(2, (w * (0.10 + rng.rand * 0.08)).to_i)
      margin_t = Math.max(2, (h * (0.10 + rng.rand * 0.08)).to_i)
      margin_b = Math.max(2, (h * (0.10 + rng.rand * 0.08)).to_i)

      inner_w = Math.max(4, w - margin_l - margin_r)
      inner_h = Math.max(4, h - margin_t - margin_b)
      margin_r = w - margin_l - inner_w
      margin_b = h - margin_t - inner_h

      img = Luster::Image.new(w, h)
      pix = img.pixels

      base_r = 0.25_f32 + rng.rand.to_f32 * 0.65_f32
      base_g = 0.25_f32 + rng.rand.to_f32 * 0.65_f32
      base_b = 0.25_f32 + rng.rand.to_f32 * 0.65_f32
      accent_r = 0.2_f32 + rng.rand.to_f32 * 0.8_f32
      accent_g = 0.2_f32 + rng.rand.to_f32 * 0.8_f32
      accent_b = 0.2_f32 + rng.rand.to_f32 * 0.8_f32
      cx = margin_l + inner_w * 0.5
      cy = margin_t + inner_h * 0.5
      rx = Math.max(1.0, inner_w * 0.5)
      ry = Math.max(1.0, inner_h * 0.5)

      y = margin_t
      while y < margin_t + inner_h
        ny = (y + 0.5 - cy) / ry
        x = margin_l
        while x < margin_l + inner_w
          nx = (x + 0.5 - cx) / rx
          # Rounded-diamond / capsule silhouette for non-trivial alpha edges
          dist = (nx * nx + ny * ny)
          if dist <= 1.05
            alpha = dist <= 0.85 ? 1.0_f32 : Math.max(0.15_f32, ((1.05 - dist) / 0.20).to_f32)
            grad = ((x - margin_l).to_f32 / inner_w.to_f32) * 0.5_f32 + ((y - margin_t).to_f32 / inner_h.to_f32) * 0.5_f32
            checker = (((x // 4) + (y // 4)) & 1) == 0 ? 0.08_f32 : -0.06_f32
            r = (base_r * (1.0_f32 - grad) + accent_r * grad + checker).clamp(0.0_f32, 1.0_f32)
            g = (base_g * (1.0_f32 - grad) + accent_g * grad + checker).clamp(0.0_f32, 1.0_f32)
            b = (base_b * (1.0_f32 - grad) + accent_b * grad - checker).clamp(0.0_f32, 1.0_f32)
            idx = (y * w + x) * 4
            pix[idx] = r
            pix[idx + 1] = g
            pix[idx + 2] = b
            pix[idx + 3] = alpha
          end
          x += 1
        end
        y += 1
      end

      # Compute exact trimmed opaque bbox of generated pixels
      min_x = w
      min_y = h
      max_x = -1
      max_y = -1
      py = 0
      while py < h
        px = 0
        while px < w
          if pix[(py * w + px) * 4 + 3] > 0.0_f32
            min_x = px if px < min_x
            min_y = py if py < min_y
            max_x = px if px > max_x
            max_y = py if py > max_y
          end
          px += 1
        end
        py += 1
      end
      trim_px = max_x >= min_x ? (max_x - min_x + 1).to_i64 * (max_y - min_y + 1).to_i64 : 0_i64

      file_path = File.join(dir, sprintf("sprite_%04d.png", i))
      Luster.write(file_path, img, format: Luster::Format::PNG)
      fsize = File.size(file_path)

      raw_px = w.to_i64 * h.to_i64
      raw_pixels += raw_px
      trimmed_all_pixels += trim_px
      trimmed_unique_pixels += trim_px
      input_png_bytes += fsize

      unique_paths << file_path
      unique_raw_px << raw_px
      unique_trim_px << trim_px
    end

    dup_count.times do |d|
      src_idx = d % unique_count
      dst_path = File.join(dir, sprintf("sprite_%04d.png", unique_count + d))
      File.copy(unique_paths[src_idx], dst_path)
      raw_pixels += unique_raw_px[src_idx]
      trimmed_all_pixels += unique_trim_px[src_idx]
      input_png_bytes += File.size(dst_path)
    end

    stats = CorpusStats.new(
      name: name,
      sprite_count: count,
      unique_count: unique_count,
      raw_pixels: raw_pixels,
      trimmed_all_pixels: trimmed_all_pixels,
      trimmed_unique_pixels: trimmed_unique_pixels,
      input_png_bytes: input_png_bytes,
    )
    File.write(meta_path, stats.to_pretty_json)
    stats
  end

  def self.read_png_dimensions(path : String) : {Int32, Int32}
    File.open(path, "rb") do |io|
      header = Bytes.new(24)
      read_len = io.read_fully?(header)
      raise "Truncated PNG header: #{path}" unless read_len
      unless header[0] == 0x89_u8 && header[1] == 0x50_u8 && header[2] == 0x4E_u8 && header[3] == 0x47_u8
        raise "Invalid PNG signature: #{path}"
      end
      w = (header[16].to_i32 << 24) | (header[17].to_i32 << 16) | (header[18].to_i32 << 8) | header[19].to_i32
      h = (header[20].to_i32 << 24) | (header[21].to_i32 << 16) | (header[22].to_i32 << 8) | header[23].to_i32
      {w, h}
    end
  end

  def self.parse_peak_rss_mb(stderr_text : String) : Float64
    {% if flag?(:darwin) %}
      if m = stderr_text.match(/(\d+)\s+maximum resident set size/)
        return m[1].to_f64 / 1_048_576.0
      end
    {% else %}
      if m = stderr_text.match(/Maximum resident set size \(kbytes\):\s*(\d+)/)
        return m[1].to_f64 / 1024.0
      end
    {% end %}
    0.0
  end

  alias TimingResult = NamedTuple(elapsed_ms: Float64, rss_mb: Float64)

  def self.measure_command(
    cmd : String,
    args : Array(String),
    chdir : String? = nil,
    env : Hash(String, String)? = nil,
  ) : TimingResult
    time_args = Array(String).new(args.size + 2)
    {% if flag?(:darwin) %}
      time_args << "-l"
    {% else %}
      time_args << "-v"
    {% end %}
    time_args << cmd
    args.each { |arg| time_args << arg }

    stdout_io = IO::Memory.new
    stderr_io = IO::Memory.new
    t0 = Time.instant
    status = Process.run(
      "/usr/bin/time",
      time_args,
      chdir: chdir,
      env: env,
      output: stdout_io,
      error: stderr_io,
    )
    elapsed_ms = (Time.instant - t0).total_milliseconds
    stderr_str = stderr_io.to_s
    unless status.success?
      raise "Command failed (#{status.exit_code}): #{cmd} #{args.join(" ")}\nSTDOUT:\n#{stdout_io}\nSTDERR:\n#{stderr_str}"
    end
    {elapsed_ms: elapsed_ms, rss_mb: parse_peak_rss_mb(stderr_str)}
  end

  def self.count_manifest_entries(tool : String, out_dir : String) : Int32
    json_files = Dir.glob(File.join(out_dir, "*.json")).sort!
    return 0 if json_files.empty?

    case tool
    when "strata (1 thread)", "strata (parallel)", "strata (--cache)"
      data = JSON.parse(File.read(json_files.first))
      data["sprites"].as_a.size
    when "spright (C++)", "spright (update)"
      data = JSON.parse(File.read(json_files.first))
      data["sprites"].as_a.size
    when "crunch (C++)", "crunch (.hash)"
      data = JSON.parse(File.read(json_files.first))
      data["textures"].as_a.sum { |tex| tex["images"].as_a.size }
    when "fastpack (Rust)", "free-tex-packer (Node.js)", "PyTexturePacker (Python)"
      json_files.sum do |jf|
        data = JSON.parse(File.read(jf))
        data["frames"].as_h.size
      end
    else
      0
    end
  end

  def self.inspect_outputs(tool : String, out_dir : String, corpus : CorpusStats, dedup : Bool) : {pages: Int32, total_px: Int64, fill_ratio: Float64, png_bytes: Int64, manifest_entries: Int32}
    pngs = Dir.glob(File.join(out_dir, "*.png")).sort!
    raise "No output PNGs generated by #{tool} in #{out_dir}" if pngs.empty?

    total_px = 0_i64
    png_bytes = 0_i64
    pngs.each do |png|
      w, h = read_png_dimensions(png)
      total_px += w.to_i64 * h.to_i64
      png_bytes += File.size(png)
    end

    numerator = dedup ? corpus.trimmed_unique_pixels : corpus.trimmed_all_pixels
    fill_ratio = total_px > 0 ? numerator.to_f64 / total_px.to_f64 : 0.0
    entries = count_manifest_entries(tool, out_dir)
    {
      pages:            pngs.size,
      total_px:         total_px,
      fill_ratio:       fill_ratio,
      png_bytes:        png_bytes,
      manifest_entries: entries,
    }
  end

  def self.write_spright_conf(
    conf_path : String,
    rel_glob : String,
    out_pattern : String,
    desc_path : String,
    extrude : Int32,
    pot : Bool,
    bleed : Bool,
  ) : Nil
    lines = [
      "max-width 2048",
      "max-height 2048",
      "padding 2 0",
      "duplicates share",
      "allow-rotate false",
      "trim rect",
    ]
    lines << "power-of-two true" if pot
    lines << "extrude #{extrude} clamp" if extrude > 0
    lines << "output #{out_pattern.inspect}"
    lines << "  alpha bleed" if bleed
    lines << "description #{desc_path.inspect}"
    lines << "glob #{rel_glob.inspect}"
    File.write(conf_path, lines.join("\n") + "\n")
  end

  def self.median(values : Array(Float64)) : Float64
    sorted = values.sort
    mid = sorted.size // 2
    sorted.size.odd? ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) * 0.5
  end

  def self.run_case(
    scenario : String,
    corpus : CorpusStats,
    tool : String,
    language : String,
    dedup : Bool,
    runs : Int32,
    work_dir : String,
    out_dir : String,
    clean_each_run : Bool,
    cmd : String,
    args : Array(String),
    chdir : String? = nil,
    env : Hash(String, String)? = nil,
  ) : RunStats
    FileUtils.mkdir_p(work_dir)

    # Warmup run
    if clean_each_run
      FileUtils.rm_rf(out_dir)
      FileUtils.mkdir_p(out_dir)
    end
    measure_command(cmd, args, chdir: chdir, env: env)
    out_info = inspect_outputs(tool, out_dir, corpus, dedup)

    times = Array(Float64).new(runs)
    rss_values = Array(Float64).new(runs)
    runs.times do
      if clean_each_run
        FileUtils.rm_rf(out_dir)
        FileUtils.mkdir_p(out_dir)
      end
      res = measure_command(cmd, args, chdir: chdir, env: env)
      times << res[:elapsed_ms]
      rss_values << res[:rss_mb]
    end

    stats = RunStats.new(
      scenario: scenario,
      corpus: corpus.name,
      tool: tool,
      language: language,
      runs: runs,
      median_ms: median(times).round(2),
      min_ms: times.min.round(2),
      max_ms: times.max.round(2),
      mean_ms: (times.sum / times.size).round(2),
      peak_rss_mb: median(rss_values).round(2),
      pages: out_info[:pages],
      total_atlas_px: out_info[:total_px],
      fill_ratio: (out_info[:fill_ratio] * 100.0).round(2),
      output_png_bytes: out_info[:png_bytes],
      manifest_entries: out_info[:manifest_entries],
      notes: "",
    )
    puts sprintf(
      "  %-24s | %-10s | %8.1f ms (min %7.1f, max %7.1f) | RSS %6.1f MB | %d pg | fill %5.1f%% | %7.1f KB | entries=%d",
      tool,
      language,
      stats.median_ms,
      stats.min_ms,
      stats.max_ms,
      stats.peak_rss_mb,
      stats.pages,
      stats.fill_ratio,
      stats.output_png_bytes / 1024.0,
      stats.manifest_entries,
    )
    stats
  end
end

repo_root = Dir.current
bench_dir = ENV["STRATA_BENCH_DIR"]? || "/tmp/strata-bench"
runs = 5
force_regen = false

OptionParser.parse do |parser|
  parser.banner = "Usage: bench_runner [options]"
  parser.on("--bench-dir PATH", "Benchmark workspace directory (default: /tmp/strata-bench)") { |v| bench_dir = v }
  parser.on("--runs N", "Measured runs per tool/scenario (default: 5)") { |v| runs = v.to_i }
  parser.on("--regen", "Force regenerate sprite fixtures") { force_regen = true }
  parser.on("-h", "--help", "Show help") { puts parser; exit 0 }
end

tools_dir = File.join(bench_dir, "tools")
fixtures_dir = File.join(bench_dir, "fixtures")
work_root = File.join(bench_dir, "work")
FileUtils.mkdir_p(fixtures_dir)
FileUtils.mkdir_p(work_root)

strata_bin = File.join(repo_root, "bin", "strata")
spright_bin = File.join(tools_dir, "spright", "spright")
crunch_bin = File.join(tools_dir, "crunch")
fastpack_bin = File.join(tools_dir, "cargo", "bin", "fastpack")
ftp_script = File.join(repo_root, "benchmarks", "adapters", "free_tex_packer.mjs")
py_bin = File.join(tools_dir, "venv", "bin", "python")
py_script = File.join(repo_root, "benchmarks", "adapters", "py_texture_packer.py")
ftp_env = {"STRATA_BENCH_NODE_MODULES" => File.join(tools_dir, "node", "node_modules")}

[strata_bin, spright_bin, crunch_bin, fastpack_bin, ftp_script, py_bin, py_script].each do |path|
  raise "Missing required tool/script: #{path}" unless File.exists?(path)
end

puts "== Generating / loading deterministic sprite corpora in #{fixtures_dir} =="
corpora = Bench::CORPUS_SPECS.map do |spec|
  st = Bench.generate_corpus(
    fixtures_dir,
    spec[:name],
    spec[:count],
    spec[:min_dim],
    spec[:max_dim],
    spec[:dup_rate],
    spec[:seed],
    force_regen,
  )
  puts sprintf(
    "  %-15s: %4d sprites (%3d unique), raw %.2f MP, trimmed_unique %.2f MP, input %.1f KB",
    st.name,
    st.sprite_count,
    st.unique_count,
    st.raw_pixels / 1_000_000.0,
    st.trimmed_unique_pixels / 1_000_000.0,
    st.input_png_bytes / 1024.0,
  )
  st
end

results = Array(RunStats).new

# Scenario A: Common Baseline across all 3 corpora
corpora.each do |corpus|
  puts "\n== Scenario A (Common Baseline): #{corpus.name} (#{corpus.sprite_count} sprites, #{corpus.unique_count} unique) =="
  in_dir = File.join(fixtures_dir, corpus.name)

  # 1. strata (1 thread)
  wdir = File.join(work_root, "A_#{corpus.name}_strata_1t")
  odir = File.join(wdir, "out")
  results << Bench.run_case("A_baseline", corpus, "strata (1 thread)", "Crystal", true, runs, wdir, odir, true, strata_bin, ["pack", in_dir, "-o", odir, "--max-width", "2048", "--max-height", "2048", "--padding", "2", "--extrude", "0", "--trim", "--no-bleed", "--jobs", "1"])

  # 2. strata (parallel)
  wdir = File.join(work_root, "A_#{corpus.name}_strata_par")
  odir = File.join(wdir, "out")
  results << Bench.run_case("A_baseline", corpus, "strata (parallel)", "Crystal", true, runs, wdir, odir, true, strata_bin, ["pack", in_dir, "-o", odir, "--max-width", "2048", "--max-height", "2048", "--padding", "2", "--extrude", "0", "--trim", "--no-bleed"])

  # 3. spright (C++)
  wdir = File.join(work_root, "A_#{corpus.name}_spright")
  odir = File.join(wdir, "out")
  FileUtils.mkdir_p(wdir)
  conf_path = File.join(wdir, "spright.conf")
  Bench.write_spright_conf(conf_path, "../../fixtures/#{corpus.name}/*.png", "out/atlas_{0-}.png", "out/atlas.json", 0, false, false)
  results << Bench.run_case("A_baseline", corpus, "spright (C++)", "C++", true, runs, wdir, odir, true, spright_bin, ["-m", "rebuild", "-i", "spright.conf"], chdir: wdir)

  # 4. crunch (C++)
  wdir = File.join(work_root, "A_#{corpus.name}_crunch")
  odir = File.join(wdir, "out")
  results << Bench.run_case("A_baseline", corpus, "crunch (C++)", "C++", true, runs, wdir, odir, true, crunch_bin, [File.join(odir, "atlas"), in_dir, "-s2048", "-p2", "-t", "-u", "-j", "-f"])

  # 5. fastpack (Rust)
  wdir = File.join(work_root, "A_#{corpus.name}_fastpack")
  odir = File.join(wdir, "out")
  results << Bench.run_case("A_baseline", corpus, "fastpack (Rust)", "Rust", true, runs, wdir, odir, true, fastpack_bin, ["pack", in_dir, "-o", odir, "--name", "atlas", "--max-width", "2048", "--max-height", "2048", "--border-padding", "0", "--shape-padding", "2", "--trim-mode", "trim", "--extrude", "0", "--no-allow-rotation", "--multipack", "--data-format", "json-hash", "--texture-format", "png"])

  # 6. free-tex-packer (Node.js)
  wdir = File.join(work_root, "A_#{corpus.name}_ftp")
  odir = File.join(wdir, "out")
  results << Bench.run_case("A_baseline", corpus, "free-tex-packer (Node.js)", "JavaScript", true, runs, wdir, odir, true, "node", [ftp_script, "--input", in_dir, "--output", odir, "--max-size", "2048", "--padding", "2", "--extrude", "0"], env: ftp_env)

  # 7. PyTexturePacker (Python)
  wdir = File.join(work_root, "A_#{corpus.name}_py")
  odir = File.join(wdir, "out")
  results << Bench.run_case("A_baseline", corpus, "PyTexturePacker (Python)", "Python", false, runs, wdir, odir, true, py_bin, [py_script, "--input", in_dir, "--output", odir, "--max-size", "2048", "--padding", "2"])
end

# Scenario B: Game-Ready Production Pack (POT + extrude 1 + bleed where supported)
corpora[1..2].each do |corpus|
  puts "\n== Scenario B (Game-Ready Pack: POT + Extrude 1 + Bleed): #{corpus.name} =="
  in_dir = File.join(fixtures_dir, corpus.name)

  wdir = File.join(work_root, "B_#{corpus.name}_strata_1t")
  odir = File.join(wdir, "out")
  results << Bench.run_case("B_gameready", corpus, "strata (1 thread)", "Crystal", true, runs, wdir, odir, true, strata_bin, ["pack", in_dir, "-o", odir, "--max-width", "2048", "--max-height", "2048", "--padding", "2", "--extrude", "1", "--trim", "--bleed", "--pot", "--jobs", "1"])

  wdir = File.join(work_root, "B_#{corpus.name}_strata_par")
  odir = File.join(wdir, "out")
  results << Bench.run_case("B_gameready", corpus, "strata (parallel)", "Crystal", true, runs, wdir, odir, true, strata_bin, ["pack", in_dir, "-o", odir, "--max-width", "2048", "--max-height", "2048", "--padding", "2", "--extrude", "1", "--trim", "--bleed", "--pot"])

  wdir = File.join(work_root, "B_#{corpus.name}_spright")
  odir = File.join(wdir, "out")
  FileUtils.mkdir_p(wdir)
  conf_path = File.join(wdir, "spright.conf")
  Bench.write_spright_conf(conf_path, "../../fixtures/#{corpus.name}/*.png", "out/atlas_{0-}.png", "out/atlas.json", 1, true, true)
  results << Bench.run_case("B_gameready", corpus, "spright (C++)", "C++", true, runs, wdir, odir, true, spright_bin, ["-m", "rebuild", "-i", "spright.conf"], chdir: wdir)

  wdir = File.join(work_root, "B_#{corpus.name}_fastpack")
  odir = File.join(wdir, "out")
  results << Bench.run_case("B_gameready", corpus, "fastpack (Rust)", "Rust", true, runs, wdir, odir, true, fastpack_bin, ["pack", in_dir, "-o", odir, "--name", "atlas", "--max-width", "2048", "--max-height", "2048", "--border-padding", "0", "--shape-padding", "2", "--trim-mode", "trim", "--extrude", "1", "--alpha-bleed", "--size-constraint", "pot", "--no-allow-rotation", "--multipack", "--data-format", "json-hash", "--texture-format", "png"])

  wdir = File.join(work_root, "B_#{corpus.name}_ftp")
  odir = File.join(wdir, "out")
  results << Bench.run_case("B_gameready", corpus, "free-tex-packer (Node.js)", "JavaScript", true, runs, wdir, odir, true, "node", [ftp_script, "--input", in_dir, "--output", odir, "--max-size", "2048", "--padding", "2", "--extrude", "1", "--pot"], env: ftp_env)
end

# Scenario C: Incremental Warm-Cache Rebuild on large_atlas
large = corpora[2]
puts "\n== Scenario C (Warm Cache No-Op Rebuild): #{large.name} =="
in_dir = File.join(fixtures_dir, large.name)

# 1. strata --cache
wdir = File.join(work_root, "C_large_strata_cache")
odir = File.join(wdir, "out")
cdir = File.join(wdir, "cache")
FileUtils.rm_rf(wdir)
FileUtils.mkdir_p(odir)
FileUtils.mkdir_p(cdir)
results << Bench.run_case("C_warm_cache", large, "strata (--cache)", "Crystal", true, runs, wdir, odir, false, strata_bin, ["pack", in_dir, "-o", odir, "--max-width", "2048", "--max-height", "2048", "--padding", "2", "--extrude", "0", "--trim", "--no-bleed", "--cache", cdir])

# 2. crunch (.hash)
wdir = File.join(work_root, "C_large_crunch_hash")
odir = File.join(wdir, "out")
FileUtils.rm_rf(wdir)
FileUtils.mkdir_p(odir)
results << Bench.run_case("C_warm_cache", large, "crunch (.hash)", "C++", true, runs, wdir, odir, false, crunch_bin, [File.join(odir, "atlas"), in_dir, "-s2048", "-p2", "-t", "-u", "-j"])

# 3. spright (update)
wdir = File.join(work_root, "C_large_spright_update")
odir = File.join(wdir, "out")
FileUtils.rm_rf(wdir)
FileUtils.mkdir_p(odir)
conf_path = File.join(wdir, "spright.conf")
Bench.write_spright_conf(conf_path, "../../fixtures/#{large.name}/*.png", "out/atlas_{0-}.png", "out/atlas.json", 0, false, false)
results << Bench.run_case("C_warm_cache", large, "spright (update)", "C++", true, runs, wdir, odir, false, spright_bin, ["-m", "update", "-i", "spright.conf"], chdir: wdir)

cpu_brand = {% if flag?(:darwin) %}
              `sysctl -n machdep.cpu.brand_string`.strip
            {% else %}
              "unknown"
            {% end %}
cpu_cores = {% if flag?(:darwin) %}
              `sysctl -n hw.ncpu`.strip.to_i
            {% else %}
              System.cpu_count.to_i
            {% end %}

report = BenchmarkReport.new(
  generated_at: Time.utc.to_s("%Y-%m-%dT%H:%M:%SZ"),
  host_os: {% if flag?(:darwin) %} `uname -srm`.strip {% else %} `uname -srm`.strip {% end %},
  cpu: cpu_brand,
  cpu_cores: cpu_cores,
  runs_per_case: runs,
  corpora: corpora,
  results: results,
)

report_path = File.join(bench_dir, "results.json")
File.write(report_path, report.to_pretty_json)
puts "\nSaved full JSON report to #{report_path}"
