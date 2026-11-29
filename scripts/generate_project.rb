# Ruby's filesystem encoding is fixed at startup. Use UTF-8 for Chinese paths.
if Encoding.find('filesystem') == Encoding::US_ASCII
  exec({ 'LANG' => 'en_US.UTF-8', 'LC_ALL' => 'en_US.UTF-8' }, RbConfig.ruby, __FILE__, *ARGV)
end
require 'xcodeproj'
Encoding.default_external = Encoding::UTF_8

root = File.expand_path('..', __dir__)
existing_path = File.join(root, 'A7C2.xcodeproj')
saved_signing = {}
if File.exist?(File.join(existing_path, 'project.pbxproj'))
  previous = Xcodeproj::Project.open(existing_path)
  previous.targets.each do |old_target|
    saved_signing[old_target.name] = {}
    old_target.build_configurations.each do |config|
      saved_signing[old_target.name][config.name] = config.build_settings.select { |key, _| ['DEVELOPMENT_TEAM', 'PRODUCT_BUNDLE_IDENTIFIER'].include?(key) }
    end
  end
end
project = Xcodeproj::Project.new(File.join(root, 'A7C2.xcodeproj'), false, 56)
project.root_object.compatibility_version = 'Xcode 14.0'
target = project.new_target(:application, 'A7C2', :ios, '15.0')
source_group = project.main_group.new_group('Sources')
(Dir.glob(File.join(root, '{A7C2,Sources}/**/*.swift')) + ['LUTLibrary.swift', 'LUTAcrylicStyle.swift', 'MonitorLUTQuickOverlay.swift'].map { |name| File.join(root, name) }).sort.each do |path|
  target.source_build_phase.add_file_reference(source_group.new_file(path.delete_prefix(root + '/')))
end
Dir.glob(File.join(root, 'A7C2/Resources/Shaders/*.metal')).sort.each do |path|
  target.source_build_phase.add_file_reference(source_group.new_file(path.delete_prefix(root + '/')))
end
# Keep both the navigator folder and explicit package/product binding for Xcode.
project.main_group.new_file('Vendor/MetalPetal').last_known_file_type = 'folder'
metal_package = project.new(Xcodeproj::Project::Object::XCLocalSwiftPackageReference)
metal_package.relative_path = 'Vendor/MetalPetal'
project.root_object.package_references << metal_package
metal_product = project.new(Xcodeproj::Project::Object::XCSwiftPackageProductDependency)
metal_product.product_name = 'MetalPetal'
metal_product.package = metal_package
target.package_product_dependencies << metal_product
metal_build = project.new(Xcodeproj::Project::Object::PBXBuildFile)
metal_build.product_ref = metal_product
target.frameworks_build_phase.files << metal_build
resources = project.main_group.new_group('Resources')
target.resources_build_phase.add_file_reference(resources.new_file('A7C2/Resources/Assets.xcassets'))
target.resources_build_phase.add_file_reference(resources.new_file('A7C2/Resources/ThirdPartyNotices.txt'))
Dir.glob(File.join(root, 'A7C2/Resources/LUTs/*.cube')).sort.each do |path|
  target.resources_build_phase.add_file_reference(resources.new_file(path.delete_prefix(root + '/')))
end
bridge = project.frameworks_group.new_file('Vendor/SonyCameraBridge.xcframework')
target.frameworks_build_phase.add_file_reference(bridge)
target.add_system_framework('Security')
target.add_system_framework('SystemConfiguration')
target.add_system_framework('CoreBluetooth')
target.add_system_framework('AVFoundation')
target.add_system_library('resolv')
resources.new_file('A7C2/Resources/Info.plist')
target.build_configurations.each do |config|
  config.build_settings.merge!({
    'PRODUCT_BUNDLE_IDENTIFIER' => 'com.dong.A7C2',
    'PRODUCT_NAME' => 'A7C2',
    'INFOPLIST_FILE' => 'A7C2/Resources/Info.plist',
    'IPHONEOS_DEPLOYMENT_TARGET' => '15.0',
    'SWIFT_VERSION' => '5.0',
    'TARGETED_DEVICE_FAMILY' => '1,2',
    'CODE_SIGN_STYLE' => 'Automatic',
    'MARKETING_VERSION' => '0.8.0',
    'CURRENT_PROJECT_VERSION' => '18',
    'ASSETCATALOG_COMPILER_APPICON_NAME' => 'AppIcon',
    'ENABLE_BITCODE' => 'NO',
    'SWIFT_STRICT_CONCURRENCY' => 'targeted'
  })
  config.build_settings.merge!(saved_signing.dig('A7C2', config.name) || {})
end
project.save
tests = project.new_target(:unit_test_bundle, 'A7C2Tests', :ios, '15.0')
tests.add_dependency(target)
test_group = project.main_group.new_group('Tests')
Dir.glob(File.join(root, 'A7C2Tests/*.swift')).sort.each do |path|
  tests.source_build_phase.add_file_reference(test_group.new_file(path.delete_prefix(root + '/')))
end
tests.build_configurations.each do |config|
  config.build_settings.merge!({
    'SWIFT_VERSION' => '5.0',
    'GENERATE_INFOPLIST_FILE' => 'YES',
    'PRODUCT_BUNDLE_IDENTIFIER' => 'com.dong.A7C2Tests',
    'IPHONEOS_DEPLOYMENT_TARGET' => '15.0',
    'TEST_HOST' => '$(BUILT_PRODUCTS_DIR)/A7C2.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/A7C2',
    'BUNDLE_LOADER' => '$(TEST_HOST)',
    'OTHER_SWIFT_FLAGS' => ['$(inherited)', '-Xcc', '-fmodule-map-file=$(SRCROOT)/Vendor/MetalPetal/Sources/MetalPetalObjectiveC/include/module.modulemap'],
    'HEADER_SEARCH_PATHS' => ['$(inherited)', '$(SRCROOT)/Vendor/MetalPetal/Sources/MetalPetalObjectiveC/include'],
    'CODE_SIGN_STYLE' => 'Automatic'
  })
  config.build_settings.merge!(saved_signing.dig('A7C2Tests', config.name) || {})
  config.build_settings['DEVELOPMENT_TEAM'] ||= saved_signing.dig('A7C2', config.name, 'DEVELOPMENT_TEAM')
end
project.save
ui_tests = project.new_target(:ui_test_bundle, 'A7C2UITests', :ios, '15.0')
ui_tests.add_dependency(target)
ui_group = project.main_group.new_group('UI Tests')
Dir.glob(File.join(root, 'A7C2UITests/*.swift')).sort.each do |path|
  ui_tests.source_build_phase.add_file_reference(ui_group.new_file(path.delete_prefix(root + '/')))
end
ui_tests.build_configurations.each do |config|
  config.build_settings.merge!({
    'SWIFT_VERSION' => '5.0', 'GENERATE_INFOPLIST_FILE' => 'YES',
    'PRODUCT_BUNDLE_IDENTIFIER' => 'com.dong.A7C2UITests',
    'TEST_TARGET_NAME' => 'A7C2', 'TARGETED_DEVICE_FAMILY' => '1,2',
    'IPHONEOS_DEPLOYMENT_TARGET' => '15.0', 'CODE_SIGN_STYLE' => 'Automatic'
  })
  config.build_settings.merge!(saved_signing.dig('A7C2UITests', config.name) || {})
  config.build_settings['DEVELOPMENT_TEAM'] ||= saved_signing.dig('A7C2', config.name, 'DEVELOPMENT_TEAM')
end
project.save
scheme = Xcodeproj::XCScheme.new
scheme.add_build_target(target)
scheme.add_build_target(tests, false)
scheme.add_test_target(tests)
scheme.add_build_target(ui_tests, false)
scheme.add_test_target(ui_tests)
scheme.set_launch_target(target)
scheme.save_as(project.path, 'A7C2', true)
obsolete_scheme = File.join(project.path, 'xcshareddata/xcschemes/A7C2-AutoWiFi.xcscheme')
File.delete(obsolete_scheme) if File.exist?(obsolete_scheme)
puts 'Generated A7C2.xcodeproj'
