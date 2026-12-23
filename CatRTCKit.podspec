Pod::Spec.new do |s|
  s.name = 'CatRTCKit'
  s.version = "1.8.0"
  s.summary = 'CatRTC voice rooms, media-mode audio and WebRTC statistics for iOS.'
  s.homepage = 'https://github.com/qssisok/catrtc-ios-sdk'
  s.license = { :type => 'MIT', :file => 'LICENSE' }
  s.author = 'Keke Audio Team'
  s.source = { :git => 'https://github.com/qssisok/catrtc-ios-sdk.git', :tag => s.version.to_s }
  s.ios.deployment_target = '15.0'
  s.swift_version = '5.0'
  s.source_files = 'Sources/**/*.swift', 'Voice/**/*.{c,h}'
  s.public_header_files = 'Voice/include/CatRTCVoice.h'
  s.private_header_files = 'Voice/RNNoise/*.h'
  s.preserve_paths = 'Voice/LICENSE-RNNoise'
  s.frameworks = 'Foundation', 'AVFoundation', 'CryptoKit', 'Network', 'UIKit', 'Accelerate'
  s.dependency 'CatRTCBindingLiveKit', '= 2.21.0.3'
end
