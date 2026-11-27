Pod::Spec.new do |s|
  s.name         = "IQLocationManager"
  s.version      = "0.0.6"
  s.summary      = "[ARCHIVED, see README for the Swift replacement] Helper for getting user's device location"
  s.homepage     = "https://github.com/InQBarna/iq-location-manager-ios"
  s.author       = { "Nacho Sanchez" => "nacho.sanchez@inqbarna.com", "Héctor Marqués" => "hector.marques@inqbarna.com"  }
  s.license      = { :type => 'MIT', :file => 'LICENSE' }

  s.ios.deployment_target = '12.0'

  s.source       = { :git => "https://github.com/InQBarna/iq-location-manager-ios.git", :tag => "0.0.6" }
  s.source_files = 'IQLocationManager/*.{h,m}'

  s.framework  = 'CoreLocation'

  s.requires_arc = true

end
