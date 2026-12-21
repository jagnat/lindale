# AGENTS.md

## Project Overview

Lindalë is a VST3 audio plugin framework in Odin (Mac + Windows), built around hot-reloading audio and UI code without restarting the DAW.

## Build Commands

Each demo plugin lives in `plugins/<name>/`. `cd` into it and run its build script: `sh build.sh <mode> [flags]` (`build.bat` on Windows). The script runs the `build.odin` shim with `-collection:lindale=<path>/src`, taking the path to the lindale checkout from the first line of `lindale_collection.txt` (`../..` for plugins in this repo; generated as `./lindale` when missing). Plain `odin run .` fails without that flag. Modes:

- `hotbuild` — rebuild only the hot-reloadable DLL. Use this during dev.
- `build` — full VST3 plugin + hot DLL, then symlinks into the system VST3 folder.
- `check` — `odin check` this plugin.
- `standalone` — build the standalone executable from the plugin's `standalone/` package.
- `unlink` — remove this plugin's link from the system VST3 folder.

Flags: `-release` (else `-debug`), `-no-hot`.

A plugin's identity lives in its `plugin.ini` (`id`, display `name`, `version`, `vendor`, `vendor_id`, optional `url`/`email`), which the build tool in `src/build/` turns into `PLUGIN_*` defines; `id` names output files and seeds the VST3 class IDs. Each plugin dir holds `build.sh`/`build.bat`, a `plugin.ini`, an identical `build.odin` shim, a `vst3/` entry package (plus `standalone/` for plugins with a standalone build), and the implementation in a fixed `src/` subpackage (e.g. `plugins/facet/src/plugin_facet.odin`).

## Style

- Tabs, not spaces.
- This is Odin, not C or Go.
- Prefer extending existing files over creating new ones.
- No `@(private)` or `@(private="file")`. Mark internal procs and globals with a `_` prefix instead, e.g. `_to_screen` (do not `_`-prefix data types).
- No space-padded vertical alignment anywhere. One space between tokens, even if surrounding code does otherwise. Vtable struct declarations are the only exception.
- Route virtually all allocations through `HostContext`'s allocators. Don't fall back to the default. `persistent_allocator` survives hot-reloads (lives until component destruction), `session_allocator` is freed on hot-reload, `frame_allocator` is cleared per frame (controller) or per process call (processor).

### Comments

- In 99% of cases, do not add comments. Only add a comment in the rare case that the code truly needs it to document something tricky.
- Keep only non-obvious info: `// 1MB instance buffer`, `// physical pixels`.
- `// TODO:` for incomplete work.
- Minimal punctuation, and very simple language only.
- ASCII only. No non-ASCII symbols (no √, ², ×, →, etc.) — write `sqrt`, `^2`, `x`, `->`.

## Architecture (summary)

Package imports enforce the hot-reload boundary:

- `src/bridge/` — shared types and vtables. Imports only Odin core. The dependency root.
- `src/sdk/` — the plugin SDK: hot-reloadable framework code (audio, UI, draw, parameters) that plugin code imports. Imports `bridge` and `dsp` only. **Never** imports a host package (`host_shared`, `vst_host`, `standalone_host`) or `platform_specific` — that rule is what keeps the plugin DLL swappable at runtime.
- `src/platform_specific/` — GPU renderers (Metal/DX11), timers, filesystem. Imports `bridge` only.
- `src/host_shared/` — static host code shared by both hosts: hotloader, state, config, logging.
- `src/vst_host/` — static VST3 layer and composition root for the VST3 build.
- `src/standalone_host/` — composition root for the standalone build.

Plugin implementations live outside `src/`, under `plugins/<name>/src/`, and import `sdk` (plus `bridge`/`dsp`) through the `lindale` collection (`import "lindale:sdk"`).

## Working Principles

**Think before coding.** Don't assume and don't hide confusion. State your assumptions up front. When a request is ambiguous, surface the interpretations instead of silently picking one. If something is genuinely unclear, ask.

**Simplicity first.** Write the minimum code that solves the problem. No speculative abstractions, no unrequested features, no error handling for scenarios that can't happen. If the solution could be half the length, it should be.

**Surgical changes.** Touch only what the task requires. Don't reformat or refactor unrelated working code. Match the surrounding style. Only remove code your changes orphaned — leave pre-existing dead code alone unless asked.
