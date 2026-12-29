#!/usr/bin/env ruby
# Creates a minimal iOS app project (one C file) whose only purpose is to make Xcode create the Apple
# Development certificate and a development provisioning profile for one bundle id with automatic signing.
# usage: ruby signprobe.rb <folder> <bundle id> <team id>
require 'xcodeproj'
require 'fileutils'

dir, bundle_id, team = ARGV
abort('usage: ruby signprobe.rb <folder> <bundle id> <team id>') unless dir && bundle_id && team
FileUtils.rm_rf(dir)
FileUtils.mkdir_p(dir)
File.write(File.join(dir, 'main.m'), <<~SRC)
  #import <UIKit/UIKit.h>
  @interface AppDelegate : UIResponder <UIApplicationDelegate>
  @property (strong, nonatomic) UIWindow *window;
  @end
  @implementation AppDelegate
  @end
  int main(int argc, char *argv[]) { @autoreleasepool { return UIApplicationMain(argc, argv, nil, @"AppDelegate"); } }
SRC
File.write(File.join(dir, 'Info.plist'), <<~PLIST)
  <?xml version="1.0" encoding="UTF-8"?>
  <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
  <plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>$(EXECUTABLE_NAME)</string>
    <key>CFBundleIdentifier</key><string>$(PRODUCT_BUNDLE_IDENTIFIER)</string>
    <key>CFBundleName</key><string>SignProbe</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>UILaunchScreen</key><dict/>
  </dict></plist>
PLIST
project = Xcodeproj::Project.new(File.join(dir, 'SignProbe.xcodeproj'))
target = project.new_target(:application, 'SignProbe', :ios, '17.0')
ref = project.main_group.new_file('main.m')
target.add_file_references([ref])
project.main_group.new_file('Info.plist')
target.build_configurations.each do |config|
  s = config.build_settings
  s['PRODUCT_BUNDLE_IDENTIFIER'] = bundle_id
  s['DEVELOPMENT_TEAM'] = team
  s['CODE_SIGN_STYLE'] = 'Automatic'
  s['INFOPLIST_FILE'] = 'Info.plist'
  s['TARGETED_DEVICE_FAMILY'] = '1,2'
  s['SDKROOT'] = 'iphoneos'
end
project.save
puts "created #{dir}/SignProbe.xcodeproj for #{bundle_id}, team #{team}"
