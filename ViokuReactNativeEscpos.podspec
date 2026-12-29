require "json"

package = JSON.parse(File.read(File.join(__dir__, "package.json")))
ios_min_version = defined?(min_ios_version_supported) ? min_ios_version_supported : "15.1"

Pod::Spec.new do |s|
  s.name          = "ViokuReactNativeEscpos"
  s.version       = package["version"]
  s.summary       = package["description"]
  s.homepage      = package["homepage"]
  s.license       = package["license"]
  s.authors       = package["author"]
  s.swift_version = "5.9"

  s.platforms     = { :ios => ios_min_version }
  s.source        = { :git => "https://github.com/vioku/react-native-escpos.git", :tag => "#{s.version}" }

  s.source_files = [
    # Cross-platform C++ Nitro HybridObjects (EscposEncoder, TscEncoder)
    "cpp/**/*.{hpp,cpp}",
    # iOS Swift implementations (non-recursive so ios/Frameworks and ios/Tests are excluded)
    "ios/*.{h,m,mm,swift}",
  ]

  s.resource_bundles = {
    "ViokuReactNativeEscpos" => ["ios/PrivacyInfo.xcprivacy"],
  }

  s.frameworks = "CoreText", "CoreGraphics", "Network", "CoreBluetooth"

  s.vendored_frameworks = [
    "ios/Frameworks/EscposFfi.xcframework",
  ]

  autolinking_rb = File.join(__dir__, "nitrogen/generated/ios/ViokuReactNativeEscpos+autolinking.rb")
  if File.exist?(autolinking_rb)
    load autolinking_rb
    add_nitrogen_files(s)
  else
    raise Pod::Informative,
      "[ViokuReactNativeEscpos] Missing generated Nitrogen bindings at #{autolinking_rb}. " \
      "If installing from a raw git clone, run `yarn nitrogen` (or `yarn prepare`) first; " \
      "published npm tarballs already include generated files."
  end

  if defined?(install_modules_dependencies)
    install_modules_dependencies(s)
  end

  s.test_spec "Tests" do |test_spec|
    test_spec.requires_app_host = true
    test_spec.source_files = "ios/Tests/*.{swift,mm}"
  end
end
