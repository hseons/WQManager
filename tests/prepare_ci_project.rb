#!/usr/bin/env ruby
# Generate an isolated conventional project for hosted Xcode 26 runners.
# The checked-in Xcode 27.2 project and signing configuration stay untouched.
require 'json'
require 'fileutils'
require 'xcodeproj'

root = File.expand_path('..', __dir__)
destination = ARGV.fetch(0)
abort 'Destination already exists' if File.exist?(destination)
FileUtils.mkdir_p(destination)
%w[WQManager WQManagerShare].each do |folder|
  FileUtils.cp_r(File.join(root, 'WQManager', folder), destination)
end
source = File.read(File.join(root, 'WQManager/WQManager.xcodeproj/project.xcproj'))
settings = JSON.parse(source.gsub(/,\s*(?=[}\]])/, ''))
project = Xcodeproj::Project.new(File.join(destination, 'WQManager.xcodeproj'))
project.root_object.development_region = settings['localizations']['development']
project.root_object.known_regions = %w[Base en zh-Hans]

def configure(configurations, settings)
  configurations.each do |configuration|
    settings.each do |key, value|
      match = key.match(/\A(.+)\[config=(.+)\]\z/)
      next if match && match[2] != configuration.name
      configuration.build_settings[match ? match[1] : key] = value
    end
  end
end

configure(project.build_configurations, settings['build-settings'])
# Each target takes the synchronized folders it belongs to, minus that folder's
# exclusions for it, plus files another folder includes for it (the same rules
# Xcode applies to the checked-in project). "/Localized: X" names the variant group X.
def membership(settings, name)
  folders = []
  inclusions = []
  settings['files'].each do |entry|
    next unless entry['kind'] == 'folder'
    exceptions = (entry['membership-exceptions'] || []).select { |rule| rule['target'] == name }
    if (entry['target-membership'] || []).include?(name)
      folders << [entry['path'], exceptions.flat_map { |rule| rule['exclusions'] || [] }]
    end
    exceptions.each do |rule|
      (rule['inclusions'] || []).each { |file| inclusions << File.join(entry['path'], file) }
    end
  end
  [folders, inclusions]
end

def add_variant(target, group, folder_path, relative_dir, resource)
  paths = Dir.glob(File.join(folder_path, relative_dir, '*.lproj', resource)).sort
  return if paths.empty?
  variant = group.new_variant_group(resource, relative_dir.empty? ? nil : relative_dir)
  paths.each do |path|
    language = File.basename(File.dirname(path), '.lproj')
    reference = variant.new_file(language + '.lproj/' + resource)
    reference.name = language
  end
  target.resources_build_phase.add_file_reference(variant)
end

targets = {}
settings['targets'].each do |definition|
  name = definition.fetch('name')
  type = definition['product-type'] == 'application' ? :application : :app_extension
  target = project.new_target(type, name, :ios, '26.0')
  configure(target.build_configurations, definition['build-settings'])
  folders, inclusions = membership(settings, name)
  folders.each do |folder, excluded|
    folder_path = File.join(destination, folder)
    group = project.main_group.new_group(name + ' ' + folder, folder)
    relative = ->(path) { path.delete_prefix(folder_path + '/') }
    Dir.glob(File.join(folder_path, '*.{m,swift}')).sort.each do |path|
      next if excluded.include?(relative.(path))
      target.source_build_phase.add_file_reference(group.new_file(relative.(path)))
    end
    resources = %w[Localizable.strings]
    if type == :application
      resources = %w[LaunchScreen.storyboard Localizable.strings InfoPlist.strings]
      files = Dir.glob(File.join(folder_path, '**', '*.xcassets')) +
              Dir.glob(File.join(folder_path, '**', 'Resources', '*'))
      files.sort.each do |path|
        next if excluded.include?(relative.(path))
        target.resources_build_phase.add_file_reference(group.new_file(relative.(path)))
      end
    end
    lproj_dirs = Dir.glob(File.join(folder_path, '**', '*.lproj')).map { |path| File.dirname(relative.(path)) }
    lproj_dirs.map { |dir| dir == '.' ? '' : dir }.uniq.sort.each do |dir|
      resources.each do |resource|
        next if excluded.include?('/Localized: ' + (dir.empty? ? resource : File.join(dir, resource)))
        add_variant(target, group, folder_path, dir, resource)
      end
    end
  end
  inclusions.each do |path|
    target.source_build_phase.add_file_reference(project.main_group.new_file(path))
  end
  targets[name] = target
end
settings['targets'].each do |definition|
  next unless definition['product-type'] == 'application'
  app = targets.fetch(definition['name'])
  embed = app.new_copy_files_build_phase('Embed App Extensions')
  embed.dst_subfolder_spec = '13'
  (definition['dependencies'] || []).each do |dependency|
    extension = targets.fetch(dependency)
    app.add_dependency(extension)
    embed.add_file_reference(extension.product_reference).settings = { 'ATTRIBUTES' => ['RemoveHeadersOnCopy'] }
  end
end
project.save
targets.each_value do |target|
  next unless target.product_type == 'com.apple.product-type.application'
  scheme = Xcodeproj::XCScheme.new
  scheme.add_build_target(target)
  scheme.set_launch_target(target)
  scheme.save_as(project.path, target.name, true)
end
puts project.path
