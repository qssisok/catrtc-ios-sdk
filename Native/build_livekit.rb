#!/usr/bin/env ruby
# Derived from LiveKit scripts/xcframework.swift, Copyright 2026 LiveKit.
# SPDX-License-Identifier: Apache-2.0
# CatRTC changes: local binary inputs, static UniFFI wrapper, CatRTC deployment targets.
# Offline build of the patched LiveKit 2.21.0 client, following scripts/xcframework.swift.
# Requires Xcode, Ruby and xcodeproj. Supply extracted 2.21.0 and livekit-ffi-xcframework
# 0.13.4 roots, the directory containing the two binary dependencies, and a new output dir.
require 'fileutils'
require 'xcodeproj'

destinations = { 'ios' => 'iOS', 'simulator' => 'iOS Simulator', 'macos' => 'macOS',
                 'catalyst' => 'macOS,variant=Mac Catalyst' }
abort "Usage: #{$0} CLIENT FFI BINARIES OUT [#{destinations.keys.join(' ')}]" if ARGV.size < 4
client, ffi, binaries, out = ARGV.shift(4).map { |path| File.expand_path(path) }
platforms = ARGV.empty? ? destinations.keys : ARGV.uniq
abort 'Unknown platform' unless (platforms - destinations.keys).empty?
abort 'Expected patched LiveKit 2.21.0' unless
  File.read("#{client}/Sources/LiveKit/LiveKit.swift").include?('version = "2.21.0"') &&
  File.read("#{client}/Sources/LiveKit/Core/RTC.swift").include?('func catrtcPrepareRoomAudio()') &&
  File.read("#{client}/Sources/LiveKit/Core/Room+Engine.swift").include?('audioJitterBufferFastAccelerate')
abort 'Expected livekit-ffi-xcframework 0.13.4' unless File.read("#{ffi}/Package.swift").include?('/0.13.4/')
abort 'Use a new output directory' if File.exist?(out)
Dir.mkdir(out)
Dir.chdir(out)
ENV['TMPDIR'] = out + '/'
FileUtils.cp_r("#{client}/Sources", 'Sources')
FileUtils.cp_r("#{ffi}/Sources/LiveKitFFI", 'LiveKitFFI')
modules = %w[LKObjCHelpers CLiveKitProto].map { |name| "$(SRCROOT)/Sources/#{name}" }
project = Xcodeproj::Project.new('LiveKit.xcodeproj')
sdk = project.new_target(:framework, 'LiveKit', :ios, '15.0', nil, :swift)
wrapper = project.new_target(:static_library, 'LiveKitFFI', :ios, '15.0', nil, :swift)
# Remove xcodeproj's SDK-specific automatic Foundation reference. Swift auto-links it.
[sdk, wrapper].each { |target| target.frameworks_build_phase.clear }
project.build_configurations.each do |config|
  config.build_settings.merge!(
    'SDKROOT' => 'auto', 'SUPPORTED_PLATFORMS' => 'iphoneos iphonesimulator macosx',
    'SUPPORTS_MACCATALYST' => 'YES', 'DERIVE_MACCATALYST_PRODUCT_BUNDLE_IDENTIFIER' => 'NO',
    'IPHONEOS_DEPLOYMENT_TARGET' => '15.0', 'IPHONEOS_DEPLOYMENT_TARGET[sdk=macosx*]' => '15.0',
    'MACOSX_DEPLOYMENT_TARGET' => '13.0', 'CODE_SIGNING_ALLOWED' => 'NO'
  )
end
# The upstream package builds the generated UniFFI wrapper in Swift 5 mode.
wrapper.build_configurations.each do |config|
  config.build_settings.replace('SWIFT_VERSION' => '5.0', 'SKIP_INSTALL' => 'YES')
end
# Emit dot-qualified module names for clients using an older Swift compiler.
swift_flags = ['$(inherited)']
flag = '-disable-module-selectors-in-module-interface'
swift_flags.concat(['-Xfrontend', flag]) if `xcrun swiftc -frontend -help-hidden`.include?(flag)
sdk.build_configurations.each do |config|
  config.build_settings.replace(
    'PRODUCT_NAME' => 'LiveKit', 'PRODUCT_BUNDLE_IDENTIFIER' => 'io.livekit.LiveKit',
    'GENERATE_INFOPLIST_FILE' => 'YES', 'CURRENT_PROJECT_VERSION' => '1', 'MARKETING_VERSION' => '1.0',
    'SKIP_INSTALL' => 'NO', 'BUILD_LIBRARY_FOR_DISTRIBUTION' => 'YES',
    'INSTALL_PATH' => '$(LOCAL_LIBRARY_DIR)/Frameworks', 'DYLIB_INSTALL_NAME_BASE' => '@rpath',
    'DEFINES_MODULE' => 'YES', 'MACH_O_TYPE' => 'mh_dylib', 'SWIFT_VERSION' => '6.0',
    'OTHER_SWIFT_FLAGS' => swift_flags,
    'HEADER_SEARCH_PATHS' => ['$(inherited)'] + modules.map { |path| "#{path}/include" },
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS' => 'LK_XCFRAMEWORK',
    'SWIFT_INCLUDE_PATHS' => ['$(inherited)'] + modules, 'SWIFT_PACKAGE_NAME' => 'livekit_client_sdk_swift'
  )
end
sdk.add_dependency(wrapper)
sdk.frameworks_build_phase.add_file_reference(wrapper.product_reference)
%w[LiveKitWebRTC RustLiveKitFFI].each do |name|
  ref = project.new_file(File.realpath("#{binaries}/#{name}.xcframework"), :absolute)
  ref.last_known_file_type = 'wrapper.xcframework'
  sdk.frameworks_build_phase.add_file_reference(ref)
  wrapper.frameworks_build_phase.add_file_reference(ref) if name == 'RustLiveKitFFI'
end
Dir['Sources/**/*.{swift,m,c}', 'LiveKitFFI/**/*.swift'].sort.each do |path|
  target = path.start_with?('Sources/') ? sdk : wrapper
  target.source_build_phase.add_file_reference(project.new_file(path))
end
Dir['Sources/LKObjCHelpers/include/*.h'].each do |path|
  sdk.headers_build_phase.add_file_reference(project.new_file(path)).settings = { 'ATTRIBUTES' => ['Public'] }
end
Dir['Sources/**/*.xcprivacy'].each { |path| sdk.resources_build_phase.add_file_reference(project.new_file(path)) }
project.save

args = %w[xcodebuild -create-xcframework]
platforms.each do |platform|
  archive = "#{out}/#{platform}.xcarchive"
  puts "Archiving #{platform} (#{out}/#{platform}.log)"
  success = system('xcodebuild', 'archive', '-project', 'LiveKit.xcodeproj', '-scheme', 'LiveKit',
                   '-configuration', 'Release', '-destination', "generic/platform=#{destinations.fetch(platform)}",
                   '-archivePath', archive, '-derivedDataPath', "#{out}/dd-#{platform}",
                   '-disableAutomaticPackageResolution', '-skipPackageUpdates', out: "#{platform}.log", err: [:child, :out])
  abort "Archive failed: see #{out}/#{platform}.log" unless success
  args.concat ['-archive', archive, '-framework', 'LiveKit.framework']
end
result = 'LiveKit.xcframework'
system(*args, '-output', "#{out}/#{result}", exception: true)
FileUtils.cp(["#{client}/LICENSE", "#{client}/NOTICE", 'Sources/CLiveKitProto/LICENSE-nanopb.txt'], result)
FileUtils.cp("#{ffi}/LICENSE", "#{result}/LICENSE-LiveKitFFI")
FileUtils.cp('Sources/LiveKit/Broadcast/NOTICE', "#{result}/NOTICE-Broadcast")
system('ditto', '-c', '-k', '--norsrc', '--keepParent', result, "#{result}.zip", exception: true)
system('shasum', '-a', '256', "#{result}.zip", exception: true)
