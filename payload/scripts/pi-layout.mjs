/**
 * pi-layout.mjs — где именно лежит установленный pi.
 *
 * Зачем: с версии pi 1.9 официальный установщик (https://pi.dev/install.ps1 и
 * install.sh) перешёл на «управляемую» установку — layout `releases-v1`:
 *
 *   ~/.pi/agent/install/managed-install.json      маркер управляемой установки
 *   ~/.pi/agent/install/current-version           какой релиз сейчас активен
 *   ~/.pi/agent/install/releases/<версия>/        сам релиз (npm ci, атомарная замена)
 *   ~/.pi/agent/bin/pi[.cmd|.ps1]                 готовая команда pi в PATH
 *
 * Старая установка — глобальный npm-пакет:
 *   %APPDATA%\npm\node_modules\@earendil-works\pi-coding-agent   (Windows)
 *   /usr/local/lib/node_modules/... или ~/.npm-global/lib/node_modules/...  (Unix)
 *
 * Раньше наша сборка искала пакет только в npm, поэтому на управляемой
 * установке русификация и проверка целостности били мимо: правки уходили в
 * лишнюю npm-копию, а запускался pi из ~/.pi/agent/bin — с английским меню.
 * Этот модуль — единственное место, где решается, какой экземпляр считать
 * активным. Его используют pi-ru-commands.mjs, check-integrity.mjs,
 * pi-overlay-sync.mjs и pi-configure.mjs.
 */

import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFileSync } from "node:child_process";

export const PACKAGE_NAME = "@earendil-works/pi-coding-agent";
export const MANAGED_MARKER = "managed-install.json";
/** Версия нашей надстройки: меняйте, когда меняется сам перевод/набор правок. */
export const OVERLAY_TAG = "ru-1";

export function agentDir(env = process.env) {
  if (env.PI_AGENT_DIR) return path.resolve(env.PI_AGENT_DIR);
  return path.join(os.homedir(), ".pi", "agent");
}

export function scriptsDir(env = process.env) {
  return path.join(agentDir(env), "scripts");
}

export function launcherPath(env = process.env) {
  const name = process.platform === "win32" ? "pi.cmd" : "pi";
  return path.join(agentDir(env), "bin", name);
}

export function readText(file) {
  try {
    return fs.readFileSync(file, "utf8").replace(/^\uFEFF/, "");
  } catch {
    return "";
  }
}

export function readJson(file, fallback = null) {
  try {
    return JSON.parse(readText(file));
  } catch {
    return fallback;
  }
}

export function packageVersion(dir) {
  if (!dir) return "";
  const pkg = readJson(path.join(dir, "package.json"));
  return pkg && typeof pkg.version === "string" ? pkg.version : "";
}

export function compareVersions(a, b) {
  const pa = String(a || "")
    .split("-")[0]
    .split(".")
    .map((n) => Number(n) || 0);
  const pb = String(b || "")
    .split("-")[0]
    .split(".")
    .map((n) => Number(n) || 0);
  for (let i = 0; i < Math.max(pa.length, pb.length, 3); i += 1) {
    const x = pa[i] || 0;
    const y = pb[i] || 0;
    if (x > y) return 1;
    if (x < y) return -1;
  }
  return 0;
}

function pkgDirInRelease(releaseDir) {
  const dir = path.join(releaseDir, "node_modules", ...PACKAGE_NAME.split("/"));
  return packageVersion(dir) ? dir : "";
}

/** Маркер управляемой установки: чужой формат не считаем своим. */
export function isManagedRoot(root) {
  if (!root) return false;
  const marker = readJson(path.join(root, MANAGED_MARKER));
  return Boolean(
    marker &&
      marker.kind === "pi-managed-install" &&
      marker.schemaVersion === 1 &&
      marker.layout === "releases-v1",
  );
}

export function managedRoots(env = process.env) {
  const roots = [];
  if (env.PI_MANAGED_INSTALL_ROOT) roots.push(path.resolve(env.PI_MANAGED_INSTALL_ROOT));
  roots.push(path.join(agentDir(env), "install"));
  return [...new Set(roots)];
}

function pickRelease(root) {
  const releases = path.join(root, "releases");
  const current = readText(path.join(root, "current-version")).trim();
  if (current) {
    const dir = path.join(releases, current);
    if (pkgDirInRelease(dir)) return { releaseDir: dir, version: current };
  }
  let names = [];
  try {
    names = fs.readdirSync(releases);
  } catch {
    return null;
  }
  // Если current-version утерян — берём самый свежий по версии релиз.
  names.sort((a, b) => compareVersions(b, a));
  for (const name of names) {
    const dir = path.join(releases, name);
    if (pkgDirInRelease(dir)) return { releaseDir: dir, version: name };
  }
  return null;
}

export function managedInstall(env = process.env) {
  for (const root of managedRoots(env)) {
    if (!isManagedRoot(root)) continue;
    const release = pickRelease(root);
    if (!release) continue;
    const pkgDir = pkgDirInRelease(release.releaseDir);
    return {
      kind: "managed",
      source: root === path.join(agentDir(env), "install") ? "agent-install" : "PI_MANAGED_INSTALL_ROOT",
      root,
      releasesDir: path.join(root, "releases"),
      releaseDir: release.releaseDir,
      pkgDir,
      version: release.version || packageVersion(pkgDir),
      binDir: path.join(agentDir(env), "bin"),
      agentDir: agentDir(env),
    };
  }
  return null;
}

/** Где npm держит глобальные пакеты. Обходимся без вызова npm там, где можно. */
export function npmGlobalRoot(env = process.env) {
  if (env.PI_NPM_ROOT) return path.resolve(env.PI_NPM_ROOT);
  const prefixes = [];
  if (env.npm_config_prefix) prefixes.push(env.npm_config_prefix);
  if (process.platform === "win32") {
    if (env.APPDATA) prefixes.push(path.join(env.APPDATA, "npm"));
  } else {
    prefixes.push(path.join(os.homedir(), ".npm-global"));
    prefixes.push("/usr/local");
    prefixes.push("/usr");
  }
  for (const prefix of prefixes) {
    const root =
      process.platform === "win32" ? path.join(prefix, "node_modules") : path.join(prefix, "lib", "node_modules");
    if (packageVersion(path.join(root, ...PACKAGE_NAME.split("/")))) return root;
  }
  // Резервный вариант: спросить npm. На Windows npm — это .cmd, его нельзя
  // запустить без оболочки, поэтому там довольствуемся известными путями.
  if (process.platform !== "win32") {
    try {
      const out = execFileSync("npm", ["root", "-g"], { encoding: "utf8", timeout: 20000 }).trim();
      if (out) return out;
    } catch {
      // npm нет — значит и npm-установки нет
    }
  }
  return "";
}

export function legacyInstall(env = process.env) {
  const root = npmGlobalRoot(env);
  if (!root) return null;
  const pkgDir = path.join(root, ...PACKAGE_NAME.split("/"));
  const version = packageVersion(pkgDir);
  if (!version) return null;
  return { kind: "legacy", source: "npm-global", root, pkgDir, version, agentDir: agentDir(env) };
}

/**
 * Активная установка pi.
 *   kind: managed | legacy | override | none
 *   pkgDir — каталог пакета @earendil-works/pi-coding-agent
 */
export function detectLayout(env = process.env) {
  if (env.PI_PACKAGE_DIR) {
    const dir = path.resolve(env.PI_PACKAGE_DIR);
    const version = packageVersion(dir);
    if (version) {
      return { kind: "override", source: "PI_PACKAGE_DIR", pkgDir: dir, version, agentDir: agentDir(env) };
    }
  }
  const managed = managedInstall(env);
  if (managed) return managed;
  const legacy = legacyInstall(env);
  if (legacy) return legacy;
  return { kind: "none", source: "", pkgDir: "", version: "", agentDir: agentDir(env) };
}

export function describeLayout(layout) {
  switch (layout.kind) {
    case "managed":
      return "управляемая установка pi " + layout.version + " (" + layout.releaseDir + ")";
    case "override":
      return "каталог из PI_PACKAGE_DIR, pi " + layout.version;
    case "legacy":
      return "глобальный npm-пакет pi " + layout.version + " (" + layout.root + ")";
    default:
      return "pi не найден";
  }
}
