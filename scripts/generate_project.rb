require 'xcodeproj'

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
project = Xcodeproj::Project.new(File.join(root, 'A7C2.xcodeproj'))
project.root_object.compatibility_version = 'Xcode 14.0'
target = project.new_target(:application, 'A7C2', :ios, '15.0')
source_group = project.main_group.new_group('Sources')
Dir.glob(File.join(root, '{A7C2,Sources}/**/*.swift')).sort.each do |path|
  target.source_build_phase.add_file_reference(source_group.new_file(path.delete_prefix(root + '/')))
end
resources = project.main_group.new_group('Resources')
target.resources_build_phase.add_file_reference(resources.new_file('A7C2/Resources/Assets.xcassets'))
target.resources_build_phase.add_file_reference(resources.new_file('A7C2/Resources/ThirdPartyNotices.txt'))
target.resources_build_phase.add_file_reference(resources.new_file('A7C2/Resources/LUTs/WarmLight.cube'))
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
    'TARGETED_DEVICE_FAMILY' => '1',
    'CODE_SIGN_STYLE' => 'Automatic',
    'MARKETING_VERSION' => '0.7.0',
    'CURRENT_PROJECT_VERSION' => '15',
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
    'CODE_SIGN_STYLE' => 'Automatic'
  })
  config.build_settings.merge!(saved_signing.dig('A7C2Tests', config.name) || {})
  config.build_settings['DEVELOPMENT_TEAM'] ||= saved_signing.dig('A7C2', config.name, 'DEVELOPMENT_TEAM')
end
project.save
scheme = Xcodeproj::XCScheme.new
scheme.add_build_target(target)
scheme.add_build_target(tests, false)
scheme.add_test_target(tests)
scheme.set_launch_target(target)
scheme.save_as(project.path, 'A7C2', true)
obsolete_scheme = File.join(project.path, 'xcshareddata/xcschemes/A7C2-AutoWiFi.xcscheme')
File.delete(obsolete_scheme) if File.exist?(obsolete_scheme)
puts 'Generated A7C2.xcodeproj'
