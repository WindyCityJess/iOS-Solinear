#!/usr/bin/env ruby
# Adds Solinear to Moonlight's Xcode project: ruby project.rb <moonlight-ios checkout>
# Expects <checkout>/Solinear to hold this folder's Solinear/ sources and Mobile.xcframework (see build.sh).
# Needs the xcodeproj gem (it comes with CocoaPods; else `gem install xcodeproj`).
require 'xcodeproj'

root = File.expand_path(ARGV[0] || abort('usage: ruby project.rb <moonlight-ios checkout>'))
project_path = File.join(root, 'Moonlight.xcodeproj')
project = Xcodeproj::Project.open(project_path)
target = project.targets.find { |t| t.name == 'Moonlight' } || abort('no Moonlight target')

SWIFTTERM_URL = 'https://github.com/GalaxNet-Ltd/SwiftTerm'
SWIFTTERM_REVISION = 'f9b958240eddb9c9248a0731e5a3474d2b98080c' # nova/main, 2026-10-27

# 1. Our sources
abort('Solinear is already in this project') if project.main_group['Solinear']
group = project.main_group.new_group('Solinear', 'Solinear')
Dir[File.join(root, 'Solinear', '*.{h,m,swift}')].sort.each do |file|
  ref = group.new_file(File.basename(file))
  target.add_file_references([ref]) unless file.end_with?('.h')
end

# 1b. Solinear's own resources: the icons as an asset catalog, and
#     the fonts and strings as a folder copied into the app as it is
catalog = group.new_file('SolAssets.xcassets')
target.resources_build_phase.add_file_reference(catalog)
folder = group.new_reference('SolRes')
folder.last_known_file_type = 'folder'
target.resources_build_phase.add_file_reference(folder)

# 2. The network helper (gomobile's static framework: linked, nothing to embed)
framework = group.new_file('Mobile.xcframework')
target.frameworks_build_phase.add_file_reference(framework)

# 3. SwiftTerm, as a Swift package pinned to one commit
package = project.new(Xcodeproj::Project::Object::XCRemoteSwiftPackageReference)
package.repositoryURL = SWIFTTERM_URL
package.requirement = { 'kind' => 'revision', 'revision' => SWIFTTERM_REVISION }
project.root_object.package_references << package
product = project.new(Xcodeproj::Project::Object::XCSwiftPackageProductDependency)
product.package = package
product.product_name = 'SwiftTerm'
target.package_product_dependencies << product
build_file = project.new(Xcodeproj::Project::Object::PBXBuildFile)
build_file.product_ref = product
target.frameworks_build_phase.files << build_file

# 4. Settings: our own app id (installs next to real Moonlight), no team, what the Go library needs
target.build_configurations.each do |config|
  s = config.build_settings
  s['PRODUCT_BUNDLE_IDENTIFIER'] = 'com.solinear.client'
  s['DEVELOPMENT_TEAM'] = ''
  # Moonlight hardcodes /Applications/Xcode.app/.../XcodeDefault.xctoolchain/usr/include. With another Xcode
  # in use (a second copy, a beta, a renamed app) that pulls in a second toolchain's headers and the build
  # fails with "redefinition of module 'SwiftBridging'". Follow the Xcode that is building instead.
  paths = [*s['HEADER_SEARCH_PATHS']].map do |path|
    path.sub(%r{\A/Applications/Xcode\.app/Contents/Developer/Toolchains/XcodeDefault\.xctoolchain}, '$(TOOLCHAIN_DIR)')
  end
  s['HEADER_SEARCH_PATHS'] = [*paths, '$(inherited)', '$(SRCROOT)/Solinear'].uniq
  s['OTHER_LDFLAGS'] = [*s['OTHER_LDFLAGS'], '$(inherited)', '-lresolv'].uniq
  build = ENV['SOLINEAR_BUILD'].to_s
  s['CURRENT_PROJECT_VERSION'] = build unless build.empty?
end

project.save

# 5. A shared scheme, so xcodebuild can build by name on a machine that never opened the project
scheme = Xcodeproj::XCScheme.new
scheme.add_build_target(target)
scheme.set_launch_target(target)
scheme.save_as(project_path, 'Solinear', true)

puts "Solinear added to #{project_path}"
