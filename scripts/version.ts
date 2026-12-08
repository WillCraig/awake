import { existsSync, readFileSync, readdirSync, statSync, writeFileSync } from "node:fs";
import { execSync } from "node:child_process";
import { join, relative } from "node:path";

/**
 * Version calculation per AGENTS.md "Versioning (hard rule)" for awake.
 *
 * The one checked-in version file is VERSION (MAJOR_MINOR, BASELINE,
 * STARTING_PATCH). PATCH is calculated from git, never hand-bumped:
 * PATCH(c) = startingPatch + count(c) - count(B), with count(c) the
 * first-parent commit count of c. With no release tag, B is the root
 * commit with starting PATCH 1, so the root commit is MAJOR.MINOR.1.
 *
 * "Am I on main?" is decided from history, never the branch name:
 * GitHub Actions checks out a detached HEAD with no branch name, so HEAD
 * counts as on main when it is on the first-parent chain of origin/main;
 * otherwise it is a side branch (or PR merge ref) and the version is the
 * landing version (first-parent count of the merge-base with origin/main,
 * plus 1).
 *
 * The Apple build number (CFBundleVersion) is the effective first-parent
 * count: count(HEAD) on main, merge-base count + 1 on a side branch.
 *
 * Run: bun scripts/version.ts [--check] [--write-swift] [--print] [--print-build-number]
 *   default (no args) prints the app version for the current checkout.
 *   --write-swift stamps the computed version into
 *     Sources/AwakeCore/GeneratedVersion.swift for the Swift build.
 *   --check validates format, placeholders, hardcoded strings, the built
 *     product (with --check-built), and (on PR events) that a
 *     MAJOR.MINOR/baseline change declares a deliberate `version-bump`.
 *
 * Non-check modes never crash on a missing git history (zip download,
 * shallow clone): they fall back to MAJOR.MINOR.0+unknown (or
 * 0.0.0+unknown if VERSION is unreadable) and build number 0. --check
 * stays strict and fails loudly instead.
 */

export interface VersionBaselineInfo {
  /** MAJOR.MINOR line, e.g. "0.0" (from VERSION). */
  majorMinor: string;
  /** Baseline commit SHA where the MAJOR.MINOR line started. */
  baselineCommit: string;
  /** PATCH value of the baseline commit. */
  startingPatch: number;
}

export interface ResolveOptions {
  commit?: string;
  mainRef?: string;
  cwd?: string;
}

const VERSION_RE = /^\d+\.\d+\.\d+$/;
const MAJOR_MINOR_RE = /^\d+\.\d+$/;
const SHA_RE = /^[0-9a-f]{40}$/;

export function isValidVersion(version: string): boolean {
  return VERSION_RE.test(version);
}

export function parseMajorMinor(version: string): string {
  if (!isValidVersion(version)) {
    throw new Error(`Invalid version "${version}": expected MAJOR.MINOR.PATCH`);
  }
  const parts = version.split(".");
  return `${parts[0]}.${parts[1]}`;
}

export function computePatch(startingPatch: number, countC: number, countB: number): number {
  return startingPatch + countC - countB;
}

export function computeVersion(majorMinor: string, startingPatch: number, countC: number, countB: number): string {
  const patch = computePatch(startingPatch, countC, countB);
  return `${majorMinor}.${patch}`;
}

/** PATCH the side branch will have when it lands: merge-base count + 1. */
export function computeLandingPatch(startingPatch: number, countMergeBase: number, countB: number): number {
  return computePatch(startingPatch, countMergeBase + 1, countB);
}

function git(args: string, cwd?: string): string {
  return execSync(`git ${args}`, { encoding: "utf8", cwd, stdio: ["ignore", "pipe", "pipe"] }).trim();
}

export function firstParentCount(commit: string, cwd?: string): number {
  const out = git(`rev-list --first-parent --count ${commit}`, cwd);
  const n = Number(out);
  if (!Number.isInteger(n) || n < 0) {
    throw new Error(`Unexpected first-parent count for ${commit}: "${out}"`);
  }
  return n;
}

export function mergeBase(a: string, b: string, cwd?: string): string {
  return git(`merge-base ${a} ${b}`, cwd);
}

export function isShallow(cwd?: string): boolean {
  try {
    return git("rev-parse --is-shallow-repository", cwd) === "true";
  } catch {
    return true;
  }
}

function requireFullHistory(cwd?: string): void {
  if (isShallow(cwd)) {
    throw new Error("shallow git clone: first-parent counts would be wrong (re-clone with fetch-depth: 0)");
  }
}

/**
 * True when the commit sits on the first-parent chain of the default
 * branch (`git rev-list --first-parent <mainRef>`), regardless of the
 * checked-out branch name. GitHub Actions `actions/checkout` always
 * leaves HEAD detached, so the branch name cannot decide this.
 */
export function isCommitOnMainChain(opts: ResolveOptions = {}): boolean {
  const commit = opts.commit ?? "HEAD";
  const mainRef = opts.mainRef ?? resolveMainRef(opts.cwd);
  let commitSha: string;
  try {
    commitSha = git(`rev-parse ${commit}`, opts.cwd);
  } catch {
    return false;
  }
  let chain: string;
  try {
    chain = git(`rev-list --first-parent ${mainRef}`, opts.cwd);
  } catch {
    return false;
  }
  return chain.split("\n").some((line) => line.trim() === commitSha);
}

/** Prefer origin/main, fall back to local main. */
export function resolveMainRef(cwd?: string): string {
  for (const ref of ["origin/main", "main"]) {
    try {
      git(`rev-parse --verify ${ref}`, cwd);
      return ref;
    } catch {
      continue;
    }
  }
  return "main";
}

export function parseVersionFile(text: string): VersionBaselineInfo {
  const fields: Record<string, string> = {};
  for (const line of text.split("\n")) {
    const trimmed = line.trim();
    if (trimmed === "" || trimmed.startsWith("#")) continue;
    const eq = trimmed.indexOf("=");
    if (eq === -1) throw new Error(`Malformed VERSION line "${line}": expected KEY=VALUE`);
    fields[trimmed.slice(0, eq).trim()] = trimmed.slice(eq + 1).trim();
  }
  const majorMinor = fields["MAJOR_MINOR"] ?? "";
  // Accept both BASELINE (this repo) and BASELINE_COMMIT (sibling repos).
  const baselineCommit = fields["BASELINE"] ?? fields["BASELINE_COMMIT"] ?? "";
  const startingPatchRaw = fields["STARTING_PATCH"] ?? "";
  if (!MAJOR_MINOR_RE.test(majorMinor)) {
    throw new Error(`VERSION MAJOR_MINOR must be MAJOR.MINOR, got "${majorMinor}"`);
  }
  if (!SHA_RE.test(baselineCommit)) {
    throw new Error(`VERSION BASELINE must be a 40-char commit SHA, got "${baselineCommit}"`);
  }
  if (!/^\d+$/.test(startingPatchRaw)) {
    throw new Error(`VERSION STARTING_PATCH must be a non-negative integer, got "${startingPatchRaw}"`);
  }
  return { majorMinor, baselineCommit, startingPatch: Number(startingPatchRaw) };
}

export function readBaseline(cwd?: string): VersionBaselineInfo {
  const root = cwd ?? process.cwd();
  const raw = readFileSync(join(root, "VERSION"), "utf8");
  return parseVersionFile(raw);
}

/** Version of the given commit itself (correct when on main). */
export function resolveHeadVersion(opts: ResolveOptions = {}): string {
  requireFullHistory(opts.cwd);
  const info = readBaseline(opts.cwd);
  const countB = firstParentCount(info.baselineCommit, opts.cwd);
  const countC = firstParentCount(opts.commit ?? "HEAD", opts.cwd);
  return computeVersion(info.majorMinor, info.startingPatch, countC, countB);
}

/** Version the current HEAD will have once merged onto main. */
export function resolveLandingVersion(opts: ResolveOptions = {}): string {
  requireFullHistory(opts.cwd);
  const info = readBaseline(opts.cwd);
  const countB = firstParentCount(info.baselineCommit, opts.cwd);
  const mainRef = opts.mainRef ?? resolveMainRef(opts.cwd);
  const base = mergeBase(opts.commit ?? "HEAD", mainRef, opts.cwd);
  const countBase = firstParentCount(base, opts.cwd);
  const patch = computeLandingPatch(info.startingPatch, countBase, countB);
  return `${info.majorMinor}.${patch}`;
}

/**
 * App version for the current checkout: HEAD's version when HEAD is on
 * the default branch's first-parent chain, otherwise the landing
 * version (merge-base + 1) for a side branch (see rule point 2).
 * Branch names are not used: checkout is detached in CI.
 */
export function resolveVersion(opts: ResolveOptions = {}): string {
  const mainRef = opts.mainRef ?? resolveMainRef(opts.cwd);
  const commit = opts.commit ?? "HEAD";
  if (commit !== "HEAD") {
    return resolveHeadVersion({ ...opts, mainRef, commit });
  }
  if (isCommitOnMainChain({ commit, mainRef, cwd: opts.cwd })) {
    return resolveHeadVersion({ ...opts, mainRef, commit });
  }
  return resolveLandingVersion({ ...opts, mainRef, commit });
}

/** Build number for the given commit itself (correct when on main). */
export function resolveHeadBuildNumber(opts: ResolveOptions = {}): string {
  requireFullHistory(opts.cwd);
  return String(firstParentCount(opts.commit ?? "HEAD", opts.cwd));
}

/** Build number the current HEAD will have once merged onto main. */
export function resolveLandingBuildNumber(opts: ResolveOptions = {}): string {
  requireFullHistory(opts.cwd);
  const mainRef = opts.mainRef ?? resolveMainRef(opts.cwd);
  const base = mergeBase(opts.commit ?? "HEAD", mainRef, opts.cwd);
  const countBase = firstParentCount(base, opts.cwd);
  return String(countBase + 1);
}

/**
 * Effective build number for the current checkout (rule point 6): the
 * first-parent count on main, the landing count on a side branch.
 */
export function resolveBuildNumber(opts: ResolveOptions = {}): string {
  const mainRef = opts.mainRef ?? resolveMainRef(opts.cwd);
  const commit = opts.commit ?? "HEAD";
  if (commit !== "HEAD") {
    return resolveHeadBuildNumber({ ...opts, mainRef, commit });
  }
  if (isCommitOnMainChain({ commit, mainRef, cwd: opts.cwd })) {
    return resolveHeadBuildNumber({ ...opts, mainRef, commit });
  }
  return resolveLandingBuildNumber({ ...opts, mainRef, commit });
}

export const GENERATED_SWIFT_RELATIVE = join("Sources", "AwakeCore", "GeneratedVersion.swift");

/**
 * Tracked placeholder in the generated file, so a fresh clone (and any
 * SwiftPM dependent) compiles with no generation step. Clearly not a
 * release version; --check fails if a build still reports it.
 */
export const PLACEHOLDER_VERSION = "0.0.0-unstamped";
export const PLACEHOLDER_BUILD_NUMBER = "0";
export const PLIST_PLACEHOLDER_VERSION = "0.0.0";

/** Fallback when git history is missing: app reports, never crashes. */
export function fallbackVersion(majorMinor: string): string {
  return `${majorMinor}.0+unknown`;
}

export function fallbackVersionFor(cwd?: string): string {
  try {
    const info = readBaseline(cwd);
    return fallbackVersion(info.majorMinor);
  } catch {
    return "0.0.0+unknown";
  }
}

/** Stamp the git-derived version into the tracked Swift file for a build. */
export function writeGeneratedSwift(version: string, buildNumber: string, cwd?: string): string {
  const root = cwd ?? process.cwd();
  const target = join(root, GENERATED_SWIFT_RELATIVE);
  const content = `// Stamped by scripts/version.ts --write-swift; do not edit by hand.
// PATCH is computed from git at build time. CI never commits this file.
public enum AwakeGeneratedVersion {
    public static let version = "${version}"
    public static let buildNumber = "${buildNumber}"
}
`;
  writeFileSync(target, content);
  return target;
}

export function readGeneratedSwiftVersion(cwd?: string): string | null {
  const target = join(cwd ?? process.cwd(), GENERATED_SWIFT_RELATIVE);
  if (!existsSync(target)) return null;
  const match = readFileSync(target, "utf8").match(/public static let version = "([^"]+)"/);
  return match ? match[1] : null;
}

export function readGeneratedSwiftBuildNumber(cwd?: string): string | null {
  const target = join(cwd ?? process.cwd(), GENERATED_SWIFT_RELATIVE);
  if (!existsSync(target)) return null;
  const match = readFileSync(target, "utf8").match(/public static let buildNumber = "([^"]+)"/);
  return match ? match[1] : null;
}

/**
 * Find hardcoded three-part version strings in app sources, so the app
 * reports the computed version instead of a typed one. The generated
 * file is excluded: it may hold only the placeholder, a stamp that
 * --check then verifies against the computed version, or the
 * +unknown fallback. Tests are also excluded (they may name versions
 * in fixtures).
 */
export function findHardcodedVersionStrings(cwd?: string): string[] {
  const root = cwd ?? process.cwd();
  const hits: string[] = [];
  const pattern = /"\d+\.\d+\.\d+"/;
  const dir = join(root, "Sources");
  if (!existsSync(dir)) return hits;
  const walk = (current: string): void => {
    for (const entry of readdirSync(current)) {
      const full = join(current, entry);
      const st = statSync(full);
      if (st.isDirectory()) {
        walk(full);
      } else if (full.endsWith(".swift") && full !== join(root, GENERATED_SWIFT_RELATIVE)) {
        if (pattern.test(readFileSync(full, "utf8"))) hits.push(relative(root, full));
      }
    }
  };
  walk(dir);
  return hits;
}

function readPlistValues(path: string): { short: string | null; bundle: string | null } {
  const xml = readFileSync(path, "utf8");
  const shortMatch = xml.match(/<key>CFBundleShortVersionString<\/key>\s*<string>([^<]*)<\/string>/);
  const bundleMatch = xml.match(/<key>CFBundleVersion<\/key>\s*<string>([^<]*)<\/string>/);
  return {
    short: shortMatch ? shortMatch[1] : null,
    bundle: bundleMatch ? bundleMatch[1] : null,
  };
}

/**
 * Checked-in Info.plists carry only obviously-fake placeholders; the
 * built bundle is stamped at build/release time. Fail on any other
 * hand-typed version.
 */
export function checkInfoPlistPlaceholders(cwd?: string): string[] {
  const root = cwd ?? process.cwd();
  const problems: string[] = [];
  const plists = [
    "Sources/AwakeMenu/Info.plist",
    "UITests/AwakeUITestHost/Info.plist",
    "UITests/AwakeUITests/Info.plist",
  ];
  for (const rel of plists) {
    const full = join(root, rel);
    if (!existsSync(full)) continue;
    const { short, bundle } = readPlistValues(full);
    if (short !== PLIST_PLACEHOLDER_VERSION) {
      problems.push(`${rel}: CFBundleShortVersionString is "${short ?? "?"}", expected placeholder "${PLIST_PLACEHOLDER_VERSION}" (builds stamp the computed version)`);
    }
    if (bundle !== PLACEHOLDER_BUILD_NUMBER) {
      problems.push(`${rel}: CFBundleVersion is "${bundle ?? "?"}", expected placeholder "${PLACEHOLDER_BUILD_NUMBER}" (builds stamp the build number)`);
    }
  }
  const cask = join(root, "packaging", "homebrew", "Casks", "awake.rb");
  if (existsSync(cask)) {
    const text = readFileSync(cask, "utf8");
    const match = text.match(/^\s*version\s+"([^"]+)"/m);
    if (match && match[1] !== PLIST_PLACEHOLDER_VERSION) {
      problems.push(`packaging/homebrew/Casks/awake.rb: version is "${match[1]}", expected placeholder "${PLIST_PLACEHOLDER_VERSION}" (bump-homebrew-tap.sh stamps the release tag)`);
    }
  }
  return problems;
}

/** Locate the built `awake` executable under .build or build/swiftpm. */
export function findBuiltExecutable(cwd?: string): string | null {
  const root = cwd ?? process.cwd();
  for (const base of [join(root, ".build"), join(root, "build", "swiftpm")]) {
    for (const config of ["debug", "release"]) {
      const candidate = join(base, config, "awake");
      if (existsSync(candidate) && statSync(candidate).isFile()) return candidate;
    }
  }
  return null;
}

/** Version the built `awake` binary reports via `--version`. */
export function builtProductVersion(cwd?: string): string | null {
  const exe = findBuiltExecutable(cwd);
  if (!exe) return null;
  try {
    const out = execSync(`"${exe}" --version`, { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] }).trim();
    const named = out.match(/^awake\s+(\S+)$/);
    if (named) return named[1];
    if (/^[^\s]+$/.test(out)) return out;
    return null;
  } catch {
    return null;
  }
}

export function builtProductContainsVersion(version: string, cwd?: string): boolean {
  return builtProductVersion(cwd) === version;
}

export function findAssembledAppPlist(cwd?: string): string | null {
  const root = cwd ?? process.cwd();
  const candidates = [
    join(root, ".build", "release-dist", "Awake.app", "Contents", "Info.plist"),
    join(root, ".build", "debug", "Awake.app", "Contents", "Info.plist"),
    join(root, "build", "swiftpm", "release-dist", "Awake.app", "Contents", "Info.plist"),
  ];
  for (const candidate of candidates) {
    if (existsSync(candidate)) return candidate;
  }
  return null;
}

export function checkIntentionalBump(input: {
  baseRef: string;
  labels: string[];
  body: string;
  cwd?: string;
}): { changed: boolean; declared: boolean } {
  const cwd = input.cwd;
  const show = (ref: string): VersionBaselineInfo => {
    const out = execSync(`git show ${ref}:VERSION`, {
      encoding: "utf8",
      cwd,
      stdio: ["ignore", "pipe", "pipe"],
    });
    return parseVersionFile(out);
  };
  let baseInfo: VersionBaselineInfo;
  try {
    baseInfo = show(input.baseRef);
  } catch {
    // Establishing the first baseline (base had no VERSION) is setup, not a bump.
    return { changed: false, declared: true };
  }
  const headInfo = readBaseline(cwd);
  const changed =
    baseInfo.majorMinor !== headInfo.majorMinor ||
    baseInfo.baselineCommit !== headInfo.baselineCommit ||
    baseInfo.startingPatch !== headInfo.startingPatch;
  if (!changed) return { changed: false, declared: true };
  const hasLabel = input.labels.some((label) => label.toLowerCase() === "version-bump");
  const bodyDeclares = /version-bump/i.test(input.body);
  return { changed: true, declared: hasLabel || bodyDeclares };
}

/** Fallback-aware resolve for non-check modes: never throws on missing git. */
export function resolveVersionOrFallback(opts: ResolveOptions = {}): string {
  try {
    return resolveVersion(opts);
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    console.error(`version: git history unavailable (${message}); falling back to ${fallbackVersionFor(opts.cwd)}`);
    return fallbackVersionFor(opts.cwd);
  }
}

export function resolveBuildNumberOrFallback(opts: ResolveOptions = {}): string {
  try {
    return resolveBuildNumber(opts);
  } catch {
    return PLACEHOLDER_BUILD_NUMBER;
  }
}

function main(): void {
  const args = process.argv.slice(2);
  const hasCheck = args.includes("--check");
  if (!hasCheck && (args.includes("--write-swift") || args.includes("--print") || args.includes("--print-build-number") || args.length === 0)) {
    const version = resolveVersionOrFallback();
    const buildNumber = resolveBuildNumberOrFallback();
    if (!hasCheck && args.includes("--write-swift")) {
      writeGeneratedSwift(version, buildNumber);
    }
    if (args.includes("--print-build-number")) {
      console.log(buildNumber);
    } else {
      if (!isValidVersion(version) && version !== fallbackVersionFor()) {
        console.error(`Computed version "${version}" is not MAJOR.MINOR.PATCH`);
        process.exit(1);
      }
      console.log(version);
    }
    return;
  }
  if (hasCheck) {
    let version: string;
    let buildNumber: string;
    try {
      version = resolveVersion();
      buildNumber = resolveBuildNumber();
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      console.error(`--check requires full git history (${message})`);
      process.exit(1);
    }
    if (!isValidVersion(version!)) {
      console.error(`Computed version "${version}" is not MAJOR.MINOR.PATCH`);
      process.exit(1);
    }
    const info = readBaseline();
    if (!version!.startsWith(`${info.majorMinor}.`)) {
      console.error(`Computed version "${version}" does not start with MAJOR.MINOR "${info.majorMinor}" from VERSION`);
      process.exit(1);
    }
    const generated = readGeneratedSwiftVersion();
    if (generated === PLACEHOLDER_VERSION) {
      console.error(`Generated Swift version is still the placeholder "${PLACEHOLDER_VERSION}" (re-run with --write-swift)`);
      process.exit(1);
    }
    if (generated !== null && generated !== version) {
      console.error(`Generated Swift version "${generated}" does not match computed version "${version}" (re-run with --write-swift)`);
      process.exit(1);
    }
    const generatedBuild = readGeneratedSwiftBuildNumber();
    if (generatedBuild === PLACEHOLDER_BUILD_NUMBER) {
      console.error(`Generated Swift build number is still the placeholder "${PLACEHOLDER_BUILD_NUMBER}" (re-run with --write-swift)`);
      process.exit(1);
    }
    if (generatedBuild !== null && generatedBuild !== buildNumber) {
      console.error(`Generated Swift build number "${generatedBuild}" does not match computed build number "${buildNumber}" (re-run with --write-swift)`);
      process.exit(1);
    }
    const hardcoded = findHardcodedVersionStrings();
    if (hardcoded.length > 0) {
      console.error(`Hardcoded version strings found (use the computed version): ${hardcoded.join(", ")}`);
      process.exit(1);
    }
    const plistProblems = checkInfoPlistPlaceholders();
    if (plistProblems.length > 0) {
      console.error(plistProblems.join("\n"));
      process.exit(1);
    }
    const requireBuilt = args.includes("--check-built");
    const exe = findBuiltExecutable();
    if (requireBuilt && !exe) {
      console.error("No built awake executable found under .build for --check-built");
      process.exit(1);
    }
    if (exe && !builtProductContainsVersion(version!)) {
      console.error(`Built product reports "${builtProductVersion() ?? "?"}" but computed version is "${version}"`);
      process.exit(1);
    }
    const appPlist = findAssembledAppPlist();
    if (appPlist) {
      const { short, bundle } = readPlistValues(appPlist);
      if (short !== version) {
        console.error(`Built Awake.app CFBundleShortVersionString is "${short ?? "?"}" but computed version is "${version}" (${appPlist})`);
        process.exit(1);
      }
      if (bundle !== buildNumber) {
        console.error(`Built Awake.app CFBundleVersion is "${bundle ?? "?"}" but computed build number is "${buildNumber}" (${appPlist})`);
        process.exit(1);
      }
    }
    const eventName = process.env["GITHUB_EVENT_NAME"] ?? "";
    const baseRefFlag = args.find((a) => a.startsWith("--base-ref="));
    const baseRef = baseRefFlag ? baseRefFlag.slice("--base-ref=".length) : (process.env["BASE_REF"] ?? "origin/main");
    const isPR = eventName === "pull_request" || baseRefFlag !== undefined;
    if (isPR) {
      let labels: string[] = [];
      try {
        labels = JSON.parse(process.env["PR_LABELS"] ?? "[]") as string[];
      } catch {
        labels = [];
      }
      const body = process.env["PR_BODY"] ?? "";
      const result = checkIntentionalBump({ baseRef, labels, body });
      if (result.changed && !result.declared) {
        console.error(
          `MAJOR.MINOR or baseline changed vs ${baseRef} without a deliberate bump (add the "version-bump" label or mention version-bump in the PR body)`,
        );
        process.exit(1);
      }
    }
    console.log(version!);
    return;
  }
  console.log(resolveVersionOrFallback());
}

const invokedAsScript = process.argv[1] !== undefined && process.argv[1].endsWith("version.ts");
if (invokedAsScript) {
  main();
}
