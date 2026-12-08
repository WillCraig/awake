import { describe, expect, it } from "bun:test";
import { execSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  computeLandingPatch,
  computePatch,
  computeVersion,
  fallbackVersion,
  firstParentCount,
  isCommitOnMainChain,
  isShallow,
  isValidVersion,
  parseMajorMinor,
  PLACEHOLDER_VERSION,
  readBaseline,
  resolveBuildNumber,
  resolveHeadBuildNumber,
  resolveHeadVersion,
  resolveLandingBuildNumber,
  resolveLandingVersion,
  resolveVersion,
  resolveVersionOrFallback,
} from "./version";

describe("version format", () => {
  it("accepts only MAJOR.MINOR.PATCH", () => {
    expect(isValidVersion("0.0.14")).toBe(true);
    expect(isValidVersion("1.0.0")).toBe(true);
    expect(isValidVersion("0.0")).toBe(false);
    expect(isValidVersion("1.0")).toBe(false);
    expect(isValidVersion("v0.0.14")).toBe(false);
    expect(isValidVersion("0.0.14-foo")).toBe(false);
    expect(isValidVersion(PLACEHOLDER_VERSION)).toBe(false);
  });

  it("extracts MAJOR.MINOR for the checked-in line", () => {
    expect(parseMajorMinor("0.0.0")).toBe("0.0");
    expect(parseMajorMinor("1.2.62")).toBe("1.2");
  });

  it("rejects a version without PATCH", () => {
    expect(() => parseMajorMinor("1.0")).toThrow();
  });
});

describe("version calculation", () => {
  it("gives the root commit the starting PATCH", () => {
    // count(root) == count(B), so PATCH == starting PATCH.
    expect(computePatch(1, 1, 1)).toBe(1);
    expect(computeVersion("0.0", 1, 1, 1)).toBe("0.0.1");
  });

  it("climbs one PATCH per first-parent commit on main", () => {
    expect(computePatch(1, 6, 1)).toBe(6);
    expect(computeVersion("0.0", 1, 6, 1)).toBe("0.0.6");
    expect(computeVersion("0.0", 1, 7, 1)).toBe("0.0.7");
  });

  it("never resets PATCH within the same MAJOR.MINOR line", () => {
    expect(computePatch(1, 2, 1)).toBe(2);
    expect(computePatch(1, 100, 1)).toBe(100);
  });

  it("landing version is merge-base count plus one", () => {
    // Side-branch commits do not count until they land: even a branch
    // with several commits only advances PATCH by one on arrival.
    // Here the merge-base is the main tip (6), so landing is 7.
    expect(computeLandingPatch(1, 6, 1)).toBe(7);
    expect(computeLandingPatch(1, 1, 1)).toBe(2);
  });

  it("respects a non-1 starting PATCH after a deliberate bump", () => {
    // New baseline at count 6 with starting PATCH 0: that commit is 1.0.0.
    expect(computeVersion("1.0", 0, 6, 6)).toBe("1.0.0");
    expect(computeVersion("1.0", 0, 7, 6)).toBe("1.0.1");
  });
});

describe("version calculation in this repo", () => {
  it("reads the checked-in baseline from VERSION", () => {
    const info = readBaseline();
    expect(info.majorMinor).toBe("0.0");
    expect(info.startingPatch).toBe(1);
    expect(info.baselineCommit).toMatch(/^[0-9a-f]{40}$/);
  });

  it("gives the root commit MAJOR.MINOR.1", () => {
    const info = readBaseline();
    expect(firstParentCount(info.baselineCommit)).toBe(1);
    expect(resolveHeadVersion({ commit: info.baselineCommit })).toBe("0.0.1");
  });

  it("gives HEAD its first-parent version on main", () => {
    const info = readBaseline();
    const countB = firstParentCount(info.baselineCommit);
    const countHead = firstParentCount("HEAD");
    const head = resolveHeadVersion();
    const landing = resolveLandingVersion();
    expect(isValidVersion(head)).toBe(true);
    expect(isValidVersion(landing)).toBe(true);
    expect(head).toBe(computeVersion(info.majorMinor, info.startingPatch, countHead, countB));
    expect(head.startsWith("0.0.")).toBe(true);
    expect(landing.startsWith("0.0.")).toBe(true);
  });

  it("gives the side branch the landing version (merge-base plus one)", () => {
    const info = readBaseline();
    const countB = firstParentCount(info.baselineCommit);
    const base = execSync("git merge-base HEAD origin/main", {
      encoding: "utf8",
      stdio: ["ignore", "pipe", "pipe"],
    }).trim();
    const countBase = firstParentCount(base);
    expect(resolveLandingVersion()).toBe(computeVersion(info.majorMinor, info.startingPatch, countBase + 1, countB));
  });

  it("resolves the app version through the same path the build uses", () => {
    const version = resolveVersion();
    expect(isValidVersion(version)).toBe(true);
    expect(version.startsWith("0.0.")).toBe(true);
  });

  it("resolves the build number as the effective first-parent count", () => {
    const build = resolveBuildNumber();
    expect(build).toMatch(/^\d+$/);
    expect(Number(build)).toBeGreaterThan(0);
    // On the 0.0 line with starting PATCH 1, PATCH equals the count.
    expect(resolveVersion().split(".")[2]).toBe(build);
  });

  it("ships a tracked placeholder so a clean checkout compiles with no generation step", () => {
    // A fresh clone must build before --write-swift ever runs; the file
    // is committed with exactly the placeholder, never a stamped version.
    const tracked = execSync("git ls-files Sources/AwakeCore/GeneratedVersion.swift", {
      encoding: "utf8",
      stdio: ["ignore", "pipe", "pipe"],
    }).trim();
    expect(tracked).toBe("Sources/AwakeCore/GeneratedVersion.swift");
    // ":file" reads the index, which in a clean checkout is the committed
    // placeholder and locally is what is staged for the next commit.
    const placeholder = execSync("git show :Sources/AwakeCore/GeneratedVersion.swift", {
      encoding: "utf8",
      stdio: ["ignore", "pipe", "pipe"],
    });
    expect(placeholder).toContain(`public static let version = "${PLACEHOLDER_VERSION}"`);
    expect(isValidVersion(PLACEHOLDER_VERSION)).toBe(false);
  });
});

describe("detached HEAD version", () => {
  function git(cwd: string, args: string): string {
    return execSync(`git ${args}`, { encoding: "utf8", cwd, stdio: ["ignore", "pipe", "pipe"] }).trim();
  }

  function commit(cwd: string, name: string, msg: string): void {
    writeFileSync(join(cwd, name), msg);
    git(cwd, "add .");
    git(cwd, `commit -m "${msg}"`);
  }

  // Main holds root + VERSION (count 2). Baseline is the root.
  function setupVersionedRepo(dir: string): string {
    git(dir, "init -b main");
    git(dir, "config user.email test@example.com");
    git(dir, "config user.name Test");
    commit(dir, "a.txt", "root");
    const root = git(dir, "rev-parse HEAD");
    writeFileSync(join(dir, "VERSION"), `MAJOR_MINOR=0.0\nBASELINE=${root}\nSTARTING_PATCH=1\n`);
    git(dir, "add VERSION");
    git(dir, 'commit -m "version"');
    return root;
  }

  it("uses HEAD's version for a detached checkout at the tip of main", () => {
    const dir = mkdtempSync(join(tmpdir(), "awake-version-"));
    try {
      setupVersionedRepo(dir);
      const tip = git(dir, "rev-parse HEAD");
      git(dir, `checkout --detach ${tip}`);
      expect(isCommitOnMainChain({ cwd: dir, mainRef: "main" })).toBe(true);
      // Count is 2, so PATCH is 2 (not the landing +1 = 3).
      expect(resolveVersion({ cwd: dir, mainRef: "main" })).toBe("0.0.2");
      expect(resolveVersion({ cwd: dir, mainRef: "main" })).toBe(resolveHeadVersion({ cwd: dir, mainRef: "main" }));
      expect(resolveBuildNumber({ cwd: dir, mainRef: "main" })).toBe("2");
      expect(resolveBuildNumber({ cwd: dir, mainRef: "main" })).toBe(resolveHeadBuildNumber({ cwd: dir, mainRef: "main" }));
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it("uses the landing version for a detached PR merge ref", () => {
    const dir = mkdtempSync(join(tmpdir(), "awake-version-"));
    try {
      setupVersionedRepo(dir);
      git(dir, "checkout -b feature");
      commit(dir, "b.txt", "feature");
      const featureTip = git(dir, "rev-parse HEAD");
      // Keep main behind and detach at the would-be merge commit.
      git(dir, "checkout --detach main");
      git(dir, `merge --no-ff ${featureTip} -m merge`);
      // The merge commit is not on main's first-parent chain.
      expect(isCommitOnMainChain({ cwd: dir, mainRef: "main" })).toBe(false);
      // Merge-base is the main tip (count 2), so landing is 0.0.3.
      expect(resolveVersion({ cwd: dir, mainRef: "main" })).toBe("0.0.3");
      expect(resolveVersion({ cwd: dir, mainRef: "main" })).toBe(resolveLandingVersion({ cwd: dir, mainRef: "main" }));
      expect(resolveBuildNumber({ cwd: dir, mainRef: "main" })).toBe("3");
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it("uses the landing version for a detached side-branch commit", () => {
    const dir = mkdtempSync(join(tmpdir(), "awake-version-"));
    try {
      setupVersionedRepo(dir);
      git(dir, "checkout -b feature");
      commit(dir, "b.txt", "feature1");
      commit(dir, "c.txt", "feature2");
      const featureTip = git(dir, "rev-parse HEAD");
      git(dir, `checkout --detach ${featureTip}`);
      expect(isCommitOnMainChain({ cwd: dir, mainRef: "main" })).toBe(false);
      // Two side commits still land as a single +1 from the main tip.
      expect(resolveVersion({ cwd: dir, mainRef: "main" })).toBe("0.0.3");
      expect(resolveVersion({ cwd: dir, mainRef: "main" })).toBe(resolveLandingVersion({ cwd: dir, mainRef: "main" }));
      expect(resolveBuildNumber({ cwd: dir, mainRef: "main" })).toBe("3");
      expect(resolveBuildNumber({ cwd: dir, mainRef: "main" })).toBe(resolveLandingBuildNumber({ cwd: dir, mainRef: "main" }));
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it("gives the same version at the PR merge ref and after the merge lands on main", () => {
    const dir = mkdtempSync(join(tmpdir(), "awake-version-"));
    try {
      setupVersionedRepo(dir);
      git(dir, "checkout -b feature");
      commit(dir, "b.txt", "feature");
      const featureTip = git(dir, "rev-parse HEAD");
      git(dir, "checkout --detach main");
      git(dir, `merge --no-ff ${featureTip} -m merge`);
      const mergeTip = git(dir, "rev-parse HEAD");
      const mergeRefVersion = resolveVersion({ cwd: dir, mainRef: "main" });
      expect(mergeRefVersion).toBe("0.0.3");
      // Land it: main now points at the merge commit.
      git(dir, `branch -f main ${mergeTip}`);
      git(dir, `checkout --detach main`);
      expect(isCommitOnMainChain({ cwd: dir, mainRef: "main" })).toBe(true);
      expect(resolveVersion({ cwd: dir, mainRef: "main" })).toBe(mergeRefVersion);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("first-parent counts in a scratch repo", () => {
  function git(cwd: string, args: string): string {
    return execSync(`git ${args}`, { encoding: "utf8", cwd, stdio: ["ignore", "pipe", "pipe"] }).trim();
  }

  function commit(cwd: string, name: string, msg: string): void {
    writeFileSync(join(cwd, name), msg);
    git(cwd, "add .");
    git(cwd, `commit -m "${msg}"`);
  }

  it("ignores side-branch commits until the merge lands", () => {
    const dir = mkdtempSync(join(tmpdir(), "awake-version-"));
    try {
      git(dir, "init -b main");
      git(dir, "config user.email test@example.com");
      git(dir, "config user.name Test");
      commit(dir, "a.txt", "root");
      const root = git(dir, "rev-parse HEAD");
      expect(firstParentCount(root, dir)).toBe(1);

      // Side branch with two commits.
      git(dir, "checkout -b feature");
      commit(dir, "b.txt", "feature1");
      commit(dir, "c.txt", "feature2");
      const featureTip = git(dir, "rev-parse HEAD");
      expect(firstParentCount(featureTip, dir)).toBe(3);

      git(dir, "checkout main");
      commit(dir, "d.txt", "main1");
      expect(firstParentCount("HEAD", dir)).toBe(2);

      // Merge the feature branch: main's first-parent chain is
      // root -> main1 -> merge (3), so side commits landed as +1.
      git(dir, `merge --no-ff ${featureTip} -m merge`);
      expect(firstParentCount("HEAD", dir)).toBe(3);
      expect(isShallow(dir)).toBe(false);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it("falls back to a clearly marked value when git history is missing", () => {
    const dir = mkdtempSync(join(tmpdir(), "awake-version-"));
    try {
      // No git repo at all: strict resolve throws, fallback does not.
      expect(() => resolveVersion({ cwd: dir })).toThrow();
      expect(resolveVersionOrFallback({ cwd: dir })).toBe("0.0.0+unknown");
      expect(fallbackVersion("0.0")).toBe("0.0.0+unknown");
      expect(isValidVersion("0.0.0+unknown")).toBe(false);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});
