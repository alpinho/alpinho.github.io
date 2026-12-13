# frozen_string_literal: true

# Social preview image
# --------------------
# Social media (Facebook, LinkedIn, ...) save the address of a page's preview
# image when a link is posted, and keep using that address afterwards. If the
# file is later renamed or deleted, old posts show an empty box.
#
# This plugin gives the site ONE preview image with a PERMANENT address
# (`social_preview.output` in _config.yml, default assets/img/social_preview.jpg)
# and rebuilds its contents from the current profile photo at every build.
# So changing the profile photo only means changing `profile.image` in
# _pages/about.md: the preview follows by itself, at the same address.
#
# It needs ImageMagick (`magick` or `convert`). If the preview cannot be made,
# the build stops with an error rather than publishing a site whose preview
# address is missing.

require 'fileutils'
require 'open3'

module SocialPreview
  LOG_PREFIX = 'Social preview:'

  DEFAULTS = {
    'enabled' => true,
    # Where the preview is published. Never change this once links are out there.
    'output' => 'assets/img/social_preview.jpg',
    # Size recommended by Facebook/LinkedIn for link previews.
    'width' => 1200,
    'height' => 630,
    # Folder of the profile photo named by `profile.image` in the about page.
    'image_dir' => 'assets/img',
    # Optional: use this image (path from the site root) instead of the profile photo.
    'source' => nil
  }.freeze

  class Error < StandardError; end

  module Builder
    module_function

    # Path (from the site root) of the image the preview is made from.
    def source_image(site, config)
      return config['source'] unless config['source'].to_s.empty?

      pages = site.pages.select { |p| p.data['profile'].is_a?(Hash) && !p.data['profile']['image'].to_s.empty? }
      page = pages.find { |p| p.data['layout'] == 'about' } || pages.first
      unless page
        raise Error, 'no page sets `profile.image` (and `social_preview.source` is not set in _config.yml)'
      end

      File.join(config['image_dir'], page.data['profile']['image'])
    end

    # ImageMagick arguments: the whole photo, centred, on a blurred and slightly
    # muted copy of itself that fills the wide frame, so nothing gets cropped.
    # All metadata is stripped.
    def arguments(input, output, width, height)
      frame = "#{width}x#{height}"
      [
        '(', input, '-auto-orient', '-background', 'white', '-alpha', 'remove', '-alpha', 'off',
        '-resize', "#{frame}^", '-gravity', 'center', '-extent', frame,
        '-blur', '0x28', '-modulate', '100,85', ')',
        '(', input, '-auto-orient', '-background', 'white', '-alpha', 'remove', '-alpha', 'off',
        '-resize', frame, ')',
        '-gravity', 'center', '-composite',
        '-strip', '-colorspace', 'sRGB', '-quality', '88',
        output
      ]
    end

    # Runs ImageMagick 7 (`magick`) or 6 (`convert`), whichever is installed.
    def render(input, output, width, height)
      args = arguments(input, output, width, height)
      %w[magick convert].each do |tool|
        begin
          log, status = Open3.capture2e(tool, *args)
        rescue Errno::ENOENT
          next # this tool is not installed; try the next one
        end
        return if status.success? && File.file?(output) && File.size(output).positive?

        raise Error, "`#{tool}` could not create the preview from #{input}: #{log.strip}"
      end
      raise Error, 'ImageMagick is not installed (neither `magick` nor `convert` was found)'
    end
  end

  class Generator < Jekyll::Generator
    safe true
    priority :low

    def generate(site)
      config = DEFAULTS.merge(site.config['social_preview'] || {})
      return unless config['enabled']

      output = config['output'].to_s.sub(%r{\A/+}, '')
      source_rel = Builder.source_image(site, config).to_s.sub(%r{\A/+}, '')
      source = File.join(site.source, source_rel)
      raise Error, "image not found: #{source_rel}" unless File.file?(source)

      # Build into Jekyll's cache folder (not into the source tree) and only
      # rebuild when the photo, the size or this plugin changed.
      cache_root = File.join(site.cache_dir, 'social_preview')
      cached = File.join(cache_root, output)
      stamp = "#{source_rel}|#{File.size(source)}|#{File.mtime(source).to_f}|" \
              "#{config['width']}x#{config['height']}|#{File.mtime(__FILE__).to_f}"
      stamp_file = "#{cached}.stamp"

      unless File.file?(cached) && File.file?(stamp_file) && File.read(stamp_file) == stamp
        FileUtils.mkdir_p(File.dirname(cached))
        Jekyll.logger.info(LOG_PREFIX, "Building #{output} from #{source_rel}")
        Builder.render(source, cached, config['width'], config['height'])
        File.write(stamp_file, stamp)
      end

      # Publish it at the permanent address. A file with the same address in
      # the source tree (a leftover) is replaced by the freshly built one.
      site.static_files.reject! { |f| f.relative_path.sub(%r{\A/+}, '') == output }
      site.static_files << Jekyll::StaticFile.new(site, cache_root, File.dirname(output), File.basename(output))

      # Tell the Open Graph tags (see _includes/metadata.html) where it is,
      # unless `og_image` was set by hand in _config.yml.
      return unless site.config['og_image'].to_s.empty?

      site.config['og_image'] = "#{site.config['url']}#{site.config['baseurl']}/#{output}"
      site.config['og_image_width'] = config['width']
      site.config['og_image_height'] = config['height']
    rescue Error => e
      raise Jekyll::Errors::FatalException, "#{LOG_PREFIX} #{e.message}"
    end
  end
end
