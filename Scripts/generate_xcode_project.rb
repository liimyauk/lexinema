#!/usr/bin/env ruby
# Generate App/Lexinema.xcodeproj from scratch.
#
# A clean, standard Xcode 16 macOS app project that:
#   * builds Lexinema.app (bundle id app.lexinema.lexinema, macOS 14.0,
#     ad-hoc signed, non-sandboxed with network client/server entitlements),
#   * references the local Swift package ../Packages/LexinemaKit,
#   * embeds & signs the 18 vendored universal XCFrameworks into
#     Lexinema.app/Contents/Frameworks,
#   * uses the existing AppIcon asset catalog.
#
# Run from anywhere:
#   ruby Scripts/generate_xcode_project.rb
#
# Requires the `xcodeproj` gem (`gem install --user-install xcodeproj`).

require 'xcodeproj'
require 'pathname'

ROOT = Pathname.new(File.expand_path('..', __dir__))
APP_DIR = ROOT + 'App'
XCODE_DIR = APP_DIR + 'Lexinema.xcodeproj'
APP_SRC = APP_DIR + 'LexinemaApp'
FRAMEWORKS = %w[
  Ass Avcodec Avfilter Avformat Avutil Dav1d Freetype Fribidi Harfbuzz
  Mbedcrypto Mbedtls Mbedx509 Mpv Png16 Swresample Swscale Uchardet Xml2
]
PACKAGE_DIR = ROOT + 'Packages' + 'LexinemaKit'
VENDOR = ROOT + 'Vendor' + 'Frameworks'

if XCODE_DIR.exist?
  puts "removing existing #{XCODE_DIR}"
  XCODE_DIR.rmtree
end

project = Xcodeproj::Project.new(XCODE_DIR.to_s)
project.root_object.attributes['LastSwiftUpdateCheck'] = '1600'
project.root_object.attributes['LastUpgradeCheck'] = '1600'
project.root_object.attributes['ORGANIZATIONNAME'] = 'Lexinema'
project.root_object.attributes['TargetAttributes'] = {}

app_target = project.new_target(:application, 'Lexinema', :osx, '14.0')

# --- Groups ---------------------------------------------------------------

app_group = project.main_group.new_group('LexinemaApp', APP_SRC.to_s)
swift_sources = Dir.glob((APP_SRC + '**' + '*.swift').to_s).sort
if swift_sources.empty?
  abort "no Swift source files found under #{APP_SRC}"
end
swift_refs = swift_sources.map do |abs_path|
  rel_path = Pathname.new(abs_path).relative_path_from(APP_SRC).to_s
  app_group.new_file(rel_path)
end
app_group.new_file('Info.plist')
app_group.new_file('Lexinema.entitlements')
app_group.new_file('LexinemaDebug.entitlements')
app_group.new_file('Assets.xcassets')

# --- Build phases ---------------------------------------------------------

swift_refs.each do |ref|
  app_target.source_build_phase.add_file_reference(ref)
end

resources_phase = app_target.resources_build_phase
resources_phase.add_file_reference(app_group.files.find { |f| f.path.end_with?('Assets.xcassets') })

# Embed & sign the 18 XCFrameworks into Contents/Frameworks.
embed_phase = app_target.new_copy_files_build_phase('Embed Frameworks')
embed_phase.dst_subfolder_spec = '10' # Frameworks destination
# Per-file attributes are set on the PBXBuildFile created by add_file_reference.

FRAMEWORKS.each do |name|
  path = (VENDOR + "#{name}.xcframework").to_s
  unless File.directory?(path)
    abort "missing vendored framework: #{path} (run Scripts/setup_frameworks.sh first)"
  end
  ref = project.main_group.new_file(path)
  ref.name = "#{name}.xcframework"
  # The same reference is linked (Frameworks phase) and embedded (Copy Files).
  app_target.frameworks_build_phase.add_file_reference(ref)
  embed_file = embed_phase.add_file_reference(ref)
  embed_file.settings = { 'ATTRIBUTES' => ['CodeSignOnCopy', 'RemoveHeadersOnCopy'] }
end

# --- Local Swift package --------------------------------------------------
#
# The app target imports LLexinemaKit (which exports LexinemaUI, LexinemaState
# and, through LexinemaUI's dependency on LexinemaCore, the core types). The
# CLibMPV / CUchardet / CLexinemaFrameGrabber C modules are imported directly
# by LexinemaAppMain.swift for the Phase 0 self-check, so the package product
# LexinemaKit must be the product that exports all of them: Package.swift keeps
# "LexinemaKit" as a single umbrella product over the UI/State stack (the C
# modules are reachable transitively through the Swift targets that depend on
# them).

package_ref = project.new(Xcodeproj::Project::Object::XCLocalSwiftPackageReference)
package_ref.relative_path = '../Packages/LexinemaKit'
project.root_object.package_references << package_ref

# The app links the LexinemaKit stack product (Swift targets only). The C
# interop modules are header-only for SwiftPM (their functionality lives in
# the vendored XCFrameworks), and Xcode 16.4 refuses to link a header-only C
# target that is listed in a library product when an app target consumes it
# (the C target emits no object file but the linker still expects one), so
# they are NOT product targets. The app's Phase 0 self-check calls the C
# functions through the same vendored frameworks with @_silgen_name
# declarations instead (no extra product needed).
PRODUCTS = %w[LexinemaKit].freeze
pkg_deps = {}
PRODUCTS.each do |product_name|
  dep = project.new(Xcodeproj::Project::Object::XCSwiftPackageProductDependency)
  dep.package = package_ref
  dep.product_name = product_name
  app_target.package_product_dependencies << dep
  pkg_deps[product_name] = dep
end
pkg_dep = pkg_deps.fetch('LexinemaKit')
# The Frameworks build phase references the package product through a
# PBXBuildFile whose "fileRef" key is the XCSwiftPackageProductDependency
# object (not a PBXFileReference). Xcodeproj's typed attribute validates that
# field, so the build file is created empty and written directly into the
# build phase's raw file list; the pbxproj is post-processed below to point
# its fileRef at the product dependency UUID.
pkg_build_file_uuid_marker = nil # package product build file is added in the post-process step below

# --- Build settings -------------------------------------------------------

common = {
  'PRODUCT_BUNDLE_IDENTIFIER' => 'app.lexinema.lexinema',
  'PRODUCT_NAME' => '$(TARGET_NAME)',
  'PRODUCT_COPYRIGHT' => 'Copyright © 2026 app.lexinema. All rights reserved.',
  'MARKETING_VERSION' => '1.3.0',
  'CURRENT_PROJECT_VERSION' => '1',
  'MACOSX_DEPLOYMENT_TARGET' => '14.0',
  'SDKROOT' => 'macosx',
  'SWIFT_VERSION' => '6.0',
  'DEVELOPMENT_LANGUAGE' => 'en',
  'INFOPLIST_FILE' => 'LexinemaApp/Info.plist',
  'GENERATE_INFOPLIST_FILE' => 'NO',
  'CODE_SIGN_IDENTITY' => '-',
  'CODE_SIGN_STYLE' => 'Manual',
  'CODE_SIGN_INJECT_BASE_ENTITLEMENTS' => 'NO',
  'DEVELOPMENT_TEAM' => '',
  'ENABLE_HARDENED_RUNTIME' => 'NO',
  'ENABLE_APP_SANDBOX' => 'NO',
  'SWIFT_EMIT_LOC_STRINGS' => 'NO',
  'COMBINE_HIDPI_IMAGES' => 'YES',
  'LD_RUNPATH_SEARCH_PATHS' => ['$(inherited)', '@executable_path/../Frameworks'],
  'FRAMEWORK_SEARCH_PATHS' => ['$(inherited)'],
  'ASSETCATALOG_COMPILER_APPICON_NAME' => 'AppIcon',
}

project.build_configurations.each do |config|
  config.build_settings['ALWAYS_SEARCH_USER_PATHS'] = 'NO'
  config.build_settings['CLANG_ENABLE_MODULES'] = 'YES'
  config.build_settings['CLANG_ENABLE_OBJC_ARC'] = 'YES'
  config.build_settings['ENABLE_STRICT_OBJC_MSGSEND'] = 'YES'
  config.build_settings['SWIFT_STRICT_CONCURRENCY'] = 'complete'
end

app_target.build_configurations.each do |config|
  common.each { |k, v| config.build_settings[k] = v }
  case config.name
  when 'Debug'
    config.build_settings['CODE_SIGN_ENTITLEMENTS'] = 'LexinemaApp/LexinemaDebug.entitlements'
    config.build_settings['ONLY_ACTIVE_ARCH'] = 'YES'
    config.build_settings['SWIFT_OPTIMIZATION_LEVEL'] = '-Onone'
    config.build_settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = 'DEBUG'
    config.build_settings['ENABLE_TESTABILITY'] = 'YES'
    config.build_settings['GCC_OPTIMIZATION_LEVEL'] = '0'
    config.build_settings['DEBUG_INFORMATION_FORMAT'] = 'dwarf'
    config.build_settings['ARCHS'] = '$(ARCHS_STANDARD)'
  when 'Release'
    config.build_settings['CODE_SIGN_ENTITLEMENTS'] = 'LexinemaApp/Lexinema.entitlements'
    config.build_settings['ONLY_ACTIVE_ARCH'] = 'NO'
    config.build_settings['SWIFT_OPTIMIZATION_LEVEL'] = '-O'
    config.build_settings['SWIFT_COMPILATION_MODE'] = 'wholemodule'
    config.build_settings['ENABLE_NS_ASSERTIONS'] = 'NO'
    config.build_settings['DEBUG_INFORMATION_FORMAT'] = 'dwarf-with-dsym'
    config.build_settings['ARCHS'] = 'arm64 x86_64'
  end
end

# SwiftPM integration needs the package product dependency to be visible to the
# Swift compiler; Xcode reads "packageProductDependencies" on the target.
app_target.package_product_dependencies << pkg_dep unless app_target.package_product_dependencies.include?(pkg_dep)

project.save

# Post-process: add the Frameworks PBXBuildFile entries for the package products.
#
# Xcode models a Swift-package product link as a PBXBuildFile whose `fileRef`
# points at the XCSwiftPackageProductDependency object. Xcodeproj's typed API
# refuses that (it validates fileRef as a PBXReference), so the entries are
# added here as raw text with fresh 24-hex UUIDs that do not collide with any
# UUID xcodeproj generated.
pbxproj_path = (XCODE_DIR + 'project.pbxproj').to_s
pbxproj = File.read(pbxproj_path, encoding: 'UTF-8')
existing_uuids = pbxproj.scan(/[0-9A-F]{24}/).uniq

def fresh_uuid(existing, extra = [])
  loop do
    candidate = format('%024X', rand(0x1_0000_0000_0000_0000_0000_0000))
    if candidate =~ /\A[0-9A-F]{24}\z/ && !existing.include?(candidate) && !extra.include?(candidate)
      existing << candidate
      return candidate
    end
  end
end

build_file_entries = []
frameworks_files_entries = []
pkg_deps.keys.each do |product_name|
  dep = pkg_deps.fetch(product_name)
  build_uuid = fresh_uuid(existing_uuids)
  build_file_entries << "\t\t#{build_uuid} /* #{product_name} in Frameworks */ = {isa = PBXBuildFile; productRef = #{dep.uuid} /* #{product_name} */; };\n"
  frameworks_files_entries << "\t\t\t\t#{build_uuid} /* #{product_name} in Frameworks */,\n"
end

# 1) file reference lines inside the PBXBuildFile section.
section_begin = pbxproj.index('/* Begin PBXBuildFile section */')
abort 'PBXBuildFile section not found' if section_begin.nil?
insert_at = pbxproj.index("\n", section_begin) + 1
pbxproj.insert(insert_at, build_file_entries.join)

# 2) files list of the target's Frameworks build phase.
frameworks_phase_id = app_target.frameworks_build_phase.uuid
phase_regex = /(#{frameworks_phase_id} \/\* Frameworks \*\/ = \{\n\t\t\tisa = PBXFrameworksBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = \(\n)/
abort "Frameworks build phase #{frameworks_phase_id} not found in pbxproj" unless pbxproj =~ phase_regex
pbxproj.sub!(phase_regex) do
  "#{$1}#{frameworks_files_entries.join}"
end

# 3) the target's packageProductDependencies must mention every product dep.
PRODUCTS.each do |product_name|
  dep_hex = pkg_deps.fetch(product_name).uuid
  unless pbxproj =~ /packageProductDependencies = \(\n[^)]*#{dep_hex}/
    abort "packageProductDependencies list missing #{product_name} product dependency"
  end
end

File.write(pbxproj_path, pbxproj, encoding: 'UTF-8')

puts "Generated #{XCODE_DIR}"
puts "Targets: #{project.targets.map(&:name).join(', ')}"
puts "package products: #{PRODUCTS.join(', ')}"
PRODUCTS.each { |n| puts "  #{n}: #{pkg_deps.fetch(n).uuid}" }
