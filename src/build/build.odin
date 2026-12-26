package build

// Build 'script' for the project

import "core:fmt"
import "core:crypto"
import "core:encoding/hex"
import "core:os"
import "core:flags"
import "core:dynlib"
import "core:encoding/ini"

Mode :: enum {
	build,
	hotbuild,
	check,
	standalone,
	unlink,
}

opts : struct {
	mode: Mode `args:"pos=0" usage:"build (default) | hotbuild | check | standalone | unlink"`,
	release: bool `usage:"Specify a release build"`,
	no_hot: bool `usage:"No hotloading"`,
}

// id from plugin.ini, names output files and seeds the class IDs
plugin: string

// Used for mac only rn
sign_identity: string

// Build-specific ID that can be used in the code
build_id: string

// Plugin identity from plugin.ini, passed to the code as PLUGIN_* defines read by sdk
manifest: map[string]string
identity_defines: [6]string

// Lets plugin code import the framework as lindale:sdk etc
// wherever this checkout lives relative to the plugin
LINDALE_COLLECTION :: "-collection:lindale=" + #directory + ".."

execute :: proc() {
	flags.parse_or_exit(&opts, os.args)

	load_manifest()
	gen_build_id()

	sign_identity = os.get_env("LINDALE_SIGN_IDENTITY", context.allocator)

	switch opts.mode {
		case .build:
			build_plugin()
		case .hotbuild:
			build_hotloaded()
		case .check:
			check_plugin()
		case .standalone:
			build_standalone()
		case .unlink:
			unlink_plugin()
	}
}

build_plugin :: proc () {
	subdir: string
	when ODIN_OS == .Windows {
		subdir = "x86_64-win"
	} else when ODIN_OS == .Darwin {
		subdir = "MacOS"
	} else when ODIN_OS == .Linux {
		subdir = "x86_64-linux"
	} else {
		#assert(false, "Unsupported OS")
	}

	// Make vst3 dir if not exist
	os.make_directory_all(fmt.tprintf("out/%s.vst3/Contents/%s", plugin, subdir))

	// Linux hosts look for <id>.so inside the bundle
	ext := ODIN_OS == .Linux ? "so" : "vst3"
	out_dylib := fmt.tprintf("out/%s.vst3/Contents/%s/%s.%s", plugin, subdir, plugin, ext)
	when ODIN_OS == .Darwin {
		if opts.release {
			// Universal binary lipo'd together, support apple silicon and old intel
			archs := [?]struct { target, suffix: string } {
				{"darwin_arm64", "arm64"},
				{"darwin_amd64", "x86_64"},
			}
			thins: [len(archs)]string
			for arch, i in archs {
				thins[i] = fmt.tprintf("out/%s.vst3/Contents/%s/%s_%s.vst3", plugin, subdir, plugin, arch.suffix)
				build_vst3_dylib(thins[i], arch.target)
			}
			ps: os.Process_State
			exec({"lipo", "-create", "-output", out_dylib, thins[0], thins[1]}, ps = &ps)
			if !ps.success {
				fmt.println("lipo failed")
				os.exit(1)
			}
			for thin in thins do os.remove(thin)
		} else {
			build_vst3_dylib(out_dylib)
		}
	} else {
		build_vst3_dylib(out_dylib)
	}

	if !opts.no_hot do build_hotloaded()

	when ODIN_OS == .Darwin { // All the postbuild garbage I need to do on mac
		mac_postbuild()
	} else when ODIN_OS == .Windows {
	}

	symlink_plugin()
}

build_vst3_dylib :: proc(out_path: string, target: string = "") {
	move_aside_if_locked(out_path)
	move_aside_if_locked(fmt.tprintf("%s.pdb", out_path[:len(out_path) - len(".vst3")]))

	args := make([dynamic]string, allocator = context.temp_allocator)
	append(&args, "odin", "build", "vst3",
		LINDALE_COLLECTION,
		fmt.tprintf("-define:PLUGIN_ID=%s", plugin),
		fmt.tprintf("-define:BUILD_ID=%s", build_id),
		"-build-mode:dynamic",
		fmt.tprintf("-out:%s", out_path),
		opts.release ? "-o:speed" : "-debug")
	append(&args, ..identity_defines[:])
	if !opts.no_hot do append(&args, "-define:HOT_DLL=true")
	if target != "" do append(&args, fmt.tprintf("-target:%s", target))
	when ODIN_OS == .Darwin {
		// on mac, we need to disable dyld exporting weak symbols across every plugin and causing shared globasls. only export our required symbols
		append(&args, fmt.tprintf("-extra-linker-flags:-install_name @loader_path/%s -Wl,-exported_symbol,_GetPluginFactory -Wl,-exported_symbol,_bundleEntry -Wl,-exported_symbol,_bundleExit", plugin))
	}
	ps: os.Process_State
	exec(args[:], ps = &ps)
	if !ps.success do os.exit(1)
}

when ODIN_OS == .Darwin {
	mac_postbuild :: proc() {
		// This is all to strip the .dylib suffix from the artifact (and debug symbols) because Odin automatically adds it
		mac_contents_path := fmt.tprintf("out/%s.vst3/Contents/MacOS", plugin)
		// Move main DLL
		os.rename(fmt.tprintf("%s/%s.vst3", mac_contents_path, plugin), fmt.tprintf("%s/%s", mac_contents_path, plugin))
		// Release builds (-o:speed) emit no dSYM; drop any stale one from earlier debug builds
		if opts.release {
			os.remove_all(fmt.tprintf("%s/%s.dSYM", mac_contents_path, plugin))
			os.remove_all(fmt.tprintf("%s/%s.vst3.dSYM", mac_contents_path, plugin))
		} else {
			// make renamed debug info directory
			os.make_directory_all(fmt.tprintf("%s/%s.dSYM/Contents/Resources/DWARF", mac_contents_path, plugin))
			// copy dylib dsym into dwarf
			os.copy_file(fmt.tprintf("%s/%s.dSYM/Contents/Resources/DWARF/%s", mac_contents_path, plugin, plugin),
				fmt.tprintf("%s/%s.vst3.dSYM/Contents/Resources/DWARF/%s.vst3", mac_contents_path, plugin, plugin))
			// rm original dylib dsym directory
			os.remove_all(fmt.tprintf("%s/%s.vst3.dSYM", mac_contents_path, plugin))
		}
		// Generate bundle Info.plist
BUNDLE_INFO :: `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>English</string>
	<key>CFBundleExecutable</key>
	<string>%s</string>
	<key>CFBundleGetInfoString</key>
	<string>%s %s</string>
	<key>CFBundleIdentifier</key>
	<string>%s.%s.vst3</string>
	<key>CFBundleName</key>
	<string>%s</string>
	<key>CFBundleShortVersionString</key>
	<string>%s</string>
	<key>CFBundleVersion</key>
	<string>%s</string>
</dict>
</plist>
`
		err := os.write_entire_file(fmt.tprintf("out/%s.vst3/Contents/Info.plist", plugin),
			fmt.tprintf(BUNDLE_INFO, plugin, plugin, manifest["version"], manifest["vendor_id"], plugin, plugin, manifest["version"], manifest["version"]))
		if err != nil {
			fmt.println("Failed to write info.plist!")
			os.exit(1)
		}
		// Strip old metadata
		exec({"xattr", "-cr", fmt.tprintf("out/%s.vst3", plugin)})
		// Codesign bundle
		codesign(fmt.tprintf("out/%s.vst3", plugin))
		// Set bundle bit
		exec({"SetFile", "-a", "B", fmt.tprintf("out/%s.vst3", plugin)})
		if opts.release && sign_identity != "" do darwin_notarize_bundle()
	}
}

build_standalone :: proc() {
	os.make_directory_all("out")

	exe: string
	when ODIN_OS == .Windows {
		exe = fmt.tprintf("out/%s_standalone.exe", plugin)
	} else {
		exe = fmt.tprintf("out/%s_standalone", plugin)
	}

	args := make([dynamic]string, allocator = context.temp_allocator)
	append(&args, "odin", "build", "standalone",
		LINDALE_COLLECTION,
		fmt.tprintf("-define:PLUGIN_ID=%s", plugin),
		fmt.tprintf("-define:BUILD_ID=%s", build_id),
		fmt.tprintf("-out:%s", exe),
		opts.release ? "-o:speed" : "-debug")
	append(&args, ..identity_defines[:])
	if !opts.no_hot do append(&args, "-define:HOT_DLL=true")
	ps: os.Process_State
	exec(args[:], ps = &ps)
	if !ps.success do os.exit(1)

	if !opts.no_hot {
		build_hotloaded()
		symlink_hot_runtime()
	}

	fmt.println("Built", exe)
}

build_hotloaded :: proc() {
	// Create out/hot if not exist
	err := os.make_directory_all("out/hot")
	if err != nil && err != .Exist {
		fmt.println("Error creating hot directory", err)
		os.exit(1)
	}

	move_aside_if_locked(fmt.tprintf("out/hot/%sHot.%s", plugin, dynlib.LIBRARY_FILE_EXTENSION))
	move_aside_if_locked(fmt.tprintf("out/hot/%sHot.pdb", plugin))

	// Build hot dll
	args := make([dynamic]string, allocator = context.temp_allocator)
	append(&args, "odin", "build", "src",
		LINDALE_COLLECTION,
		fmt.tprintf("-define:BUILD_ID=%s", build_id),
		"-build-mode:dynamic",
		fmt.tprintf("-out:out/hot/%sHot.%s", plugin, dynlib.LIBRARY_FILE_EXTENSION),
		opts.release ? "-o:speed" : "-debug")
	append(&args, ..identity_defines[:])
	when ODIN_OS == .Darwin {
		// other exports would share globals with the host
		append(&args, "-extra-linker-flags:-Wl,-exported_symbol,_get_plugin_api")
	}
	ps: os.Process_State
	exec(args[:], ps = &ps)
	if !ps.success do os.exit(1)

	// Code sign on mac
	when ODIN_OS == .Darwin {
		codesign(fmt.tprintf("out/hot/%sHot.%s", plugin, dynlib.LIBRARY_FILE_EXTENSION))
	}
}

// a crashed host can linger as a zombie that keeps its dlls mapped until reboot
// mapped files can't be overwritten or deleted but can still be renamed
move_aside_if_locked :: proc(path: string) {
	when ODIN_OS == .Windows {
		if !os.exists(path) || os.remove(path) == nil do return
		for i in 0..<1000 {
			stale := fmt.tprintf("%s.stale%d", path, i)
			if os.exists(stale) && os.remove(stale) != nil do continue
			if os.rename(path, stale) == nil {
				fmt.println("Moved locked", path, "to", stale)
				return
			}
		}
	}
}

symlink_plugin :: proc() {
	cwd, err := os.get_working_directory(context.allocator)
	if err != nil {
		fmt.println("Failed to get working directory!")
		os.exit(1)
	}

	when ODIN_OS == .Darwin {
		home := os.get_env("HOME", context.allocator)
		// -sfn flags replace a stale/dangling link in place
		vst3_link := fmt.tprintf("%s/Library/Audio/Plug-Ins/VST3/%s.vst3", home, plugin)
		exec({"ln", "-sfn", fmt.tprintf("%s/out/%s.vst3", cwd, plugin), vst3_link})
		fmt.println("Linked", vst3_link)
	} else when ODIN_OS == .Windows {
		// Junctions (/J flag) need no admin, unlike symlinks
		// The rmdir drops stale junction first
		vst3_dir := fmt.tprintf("%s\\Programs\\Common\\VST3", os.get_env("LOCALAPPDATA", context.allocator))
		os.make_directory_all(vst3_dir)
		exec({"cmd", "/c", "rmdir", fmt.tprintf("%s\\%s.vst3", vst3_dir, plugin)})
		exec({"cmd", "/c", "mklink", "/J", fmt.tprintf("%s\\%s.vst3", vst3_dir, plugin), fmt.tprintf("%s\\out\\%s.vst3", cwd, plugin)})
	} else when ODIN_OS == .Linux {
		vst3_dir := fmt.tprintf("%s/.vst3", os.get_env("HOME", context.allocator))
		os.make_directory_all(vst3_dir)
		vst3_link := fmt.tprintf("%s/%s.vst3", vst3_dir, plugin)
		exec({"ln", "-sfn", fmt.tprintf("%s/out/%s.vst3", cwd, plugin), vst3_link})
		fmt.println("Linked", vst3_link)
	}

	symlink_hot_runtime()
}

// removes only the link, out/ is left alone
unlink_plugin :: proc() {
	vst3_link: string
	when ODIN_OS == .Darwin {
		vst3_link = fmt.tprintf("%s/Library/Audio/Plug-Ins/VST3/%s.vst3", os.get_env("HOME", context.allocator), plugin)
		exec({"rm", "-f", vst3_link})
	} else when ODIN_OS == .Windows {
		// rmdir on a junction removes just the junction
		vst3_link = fmt.tprintf("%s\\Programs\\Common\\VST3\\%s.vst3", os.get_env("LOCALAPPDATA", context.allocator), plugin)
		exec({"cmd", "/c", "rmdir", vst3_link})
	} else when ODIN_OS == .Linux {
		vst3_link = fmt.tprintf("%s/.vst3/%s.vst3", os.get_env("HOME", context.allocator), plugin)
		exec({"rm", "-f", vst3_link})
	}
	fmt.println("Unlinked", vst3_link)
}

// link the hot dir at out/hot so the hotloader finds fresh DLLs
symlink_hot_runtime :: proc() {
	cwd, err := os.get_working_directory(context.allocator)
	if err != nil {
		fmt.println("Failed to get working directory!")
		os.exit(1)
	}

	when ODIN_OS == .Darwin {
		home := os.get_env("HOME", context.allocator)
		runtime_dir := fmt.tprintf("%s/Library/Application Support/%s/%s", home, manifest["vendor_id"], plugin)
		os.make_directory_all(runtime_dir)
		exec({"ln", "-sfn", fmt.tprintf("%s/out/hot", cwd), fmt.tprintf("%s/hot", runtime_dir)})
		fmt.println("Linked", fmt.tprintf("%s/hot", runtime_dir))
	} else when ODIN_OS == .Windows {
		runtime_dir := fmt.tprintf("%s\\%s\\%s", os.get_env("APPDATA", context.allocator), manifest["vendor_id"], plugin)
		os.make_directory_all(runtime_dir)
		exec({"cmd", "/c", "rmdir", fmt.tprintf("%s\\hot", runtime_dir)})
		exec({"cmd", "/c", "mklink", "/J", fmt.tprintf("%s\\hot", runtime_dir), fmt.tprintf("%s\\out\\hot", cwd)})
	} else when ODIN_OS == .Linux {
		// Must match get_pref_path in filesys_linux.odin
		data_home := os.get_env("XDG_DATA_HOME", context.allocator)
		if data_home == "" do data_home = fmt.tprintf("%s/.local/share", os.get_env("HOME", context.allocator))
		runtime_dir := fmt.tprintf("%s/%s/%s", data_home, manifest["vendor_id"], plugin)
		os.make_directory_all(runtime_dir)
		exec({"ln", "-sfn", fmt.tprintf("%s/out/hot", cwd), fmt.tprintf("%s/hot", runtime_dir)})
		fmt.println("Linked", fmt.tprintf("%s/hot", runtime_dir))
	}
}

check_plugin :: proc() {
	ps: os.Process_State
	exec({
		"odin", "check", "src",
		LINDALE_COLLECTION,
		"-no-entry-point",
	}, ps = &ps)
	if !ps.success {
		fmt.println(plugin, "FAILED")
		os.exit(1)
	}
	fmt.println(plugin, "SUCCEEDED")
}

load_manifest :: proc() {
	m, err := ini.load_map_from_path("plugin.ini", context.allocator)
	if err != nil {
		fmt.println("Missing plugin.ini in the plugin directory")
		os.exit(1)
	}
	manifest = m[""]
	for key in ([?]string{"id", "version", "vendor", "vendor_id"}) {
		if manifest[key] == "" {
			fmt.printfln("plugin.ini needs a %s", key)
			os.exit(1)
		}
	}
	plugin = manifest["id"]
	if manifest["name"] == "" do manifest["name"] = plugin
	identity_defines = {
		fmt.aprintf("-define:PLUGIN_NAME=%s", manifest["name"]),
		fmt.aprintf("-define:PLUGIN_VERSION=%s", manifest["version"]),
		fmt.aprintf("-define:PLUGIN_VENDOR=%s", manifest["vendor"]),
		fmt.aprintf("-define:PLUGIN_VENDOR_ID=%s", manifest["vendor_id"]),
		fmt.aprintf("-define:PLUGIN_URL=%s", manifest["url"]),
		fmt.aprintf("-define:PLUGIN_EMAIL=%s", manifest["email"]),
	}
}

gen_build_id :: proc() {
	bytes: [8]u8
	crypto.rand_bytes(bytes[:])
	hex_str := hex.encode(bytes[:])
	build_id = string(hex_str)
	fmt.println("Build id:", build_id)
}

when ODIN_OS == .Darwin {
	codesign :: proc(path: string) {
		args := make([dynamic]string)
		append(&args, "codesign", "--force")
		if opts.release && sign_identity != "" {
			// Hardened runtime and secure timestamp are needed for notarization
			append(&args, "--options", "runtime", "--timestamp", "--sign", sign_identity)
		} else {
			append(&args, "--sign", "-")
		}
		append(&args, path)
		ps: os.Process_State
		exec(args[:], ps = &ps)
		if !ps.success {
			fmt.println("Codesign failed for", path)
			os.exit(1)
		}
	}

	darwin_notarize_bundle :: proc() {
		profile := os.get_env("LINDALE_NOTARY_PROFILE", context.allocator)
		if profile == "" {
			fmt.println("LINDALE_NOTARY_PROFILE unset, skipping notarization")
			return
		}
		bundle := fmt.tprintf("out/%s.vst3", plugin)
		zip := fmt.tprintf("out/%s.vst3.zip", plugin)
		// notarytool only accepts a zip/dmg/pkg and not a bare bundle
		exec({"ditto", "-c", "-k", "--keepParent", bundle, zip})
		ps: os.Process_State
		exec({"xcrun", "notarytool", "submit", zip, "--keychain-profile", profile, "--wait"}, ps = &ps)
		os.remove(zip)
		if !ps.success {
			fmt.println("Notarization failed")
			os.exit(1)
		}
		// staple the ticket so the bundle validates offline
		exec({"xcrun", "stapler", "staple", bundle})
	}
}

exec :: proc(args: []string, ps: ^os.Process_State = nil) -> (err: os.Error) {
	// fmt.println("CMD:", args)
	desc := os.Process_Desc{
		working_dir = ".",
		command = args,
		env = nil,
		stdout = os.stdout,
		stderr = os.stderr,
	}
	os.flush(os.stdout)
	p := os.process_start(desc) or_return
	state :=  os.process_wait(p) or_return
	if ps != nil {
		ps^ = state
		// odin always sets success to true on windows
		ps.success = state.exit_code == 0
	}

	return nil
}
