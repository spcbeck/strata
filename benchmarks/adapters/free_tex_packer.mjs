import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";

function parseArgs(argv) {
  const args = {
    input: "",
    output: "",
    maxSize: 2048,
    padding: 2,
    extrude: 0,
    pot: false,
  };
  for (let i = 0; i < argv.length; i += 1) {
    const flag = argv[i];
    if (flag === "--input") {
      args.input = argv[++i];
    } else if (flag === "--output") {
      args.output = argv[++i];
    } else if (flag === "--max-size") {
      args.maxSize = Number.parseInt(argv[++i], 10);
    } else if (flag === "--padding") {
      args.padding = Number.parseInt(argv[++i], 10);
    } else if (flag === "--extrude") {
      args.extrude = Number.parseInt(argv[++i], 10);
    } else if (flag === "--pot") {
      args.pot = true;
    } else {
      throw new Error(`Unknown flag: ${flag}`);
    }
  }
  if (!args.input || !args.output) {
    throw new Error("Usage: free_tex_packer.mjs --input <dir> --output <dir> [--max-size N] [--padding N] [--extrude N] [--pot]");
  }
  return args;
}

function collectPngs(dir, baseDir = dir) {
  const entries = fs.readdirSync(dir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name));
  const files = [];
  for (const entry of entries) {
    const fullPath = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      files.push(...collectPngs(fullPath, baseDir));
    } else if (entry.isFile() && entry.name.toLowerCase().endsWith(".png")) {
      const rel = path.relative(baseDir, fullPath).split(path.sep).join("/");
      files.push({ path: rel, contents: fs.readFileSync(fullPath) });
    }
  }
  return files;
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  const nodeModules = process.env.STRATA_BENCH_NODE_MODULES || "/tmp/strata-bench/tools/node/node_modules";
  const require = createRequire(import.meta.url);
  const { packAsync } = require(path.join(nodeModules, "free-tex-packer-core"));

  fs.mkdirSync(args.output, { recursive: true });
  const images = collectPngs(args.input);
  const files = await packAsync(images, {
    textureName: "atlas",
    width: args.maxSize,
    height: args.maxSize,
    fixedSize: false,
    powerOfTwo: args.pot,
    padding: args.padding,
    extrude: args.extrude,
    allowRotation: false,
    detectIdentical: true,
    allowTrim: true,
    packer: "MaxRectsBin",
    exporter: "JsonHash",
    removeFileExtension: true,
  });

  for (const item of files) {
    const outPath = path.join(args.output, item.name);
    fs.mkdirSync(path.dirname(outPath), { recursive: true });
    fs.writeFileSync(outPath, item.buffer);
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
