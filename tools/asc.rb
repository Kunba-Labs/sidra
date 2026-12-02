#!/usr/bin/env ruby
# frozen_string_literal: true

# App Store Connect, from the command line. The whole release is doable from the
# App Store Connect API (adapted from Kunba Labs' other apps). App privacy answers
# are the one part the API does not cover: set them once in App Store Connect.
#
#   ruby tools/asc.rb state                      what is live, what is in review
#   ruby tools/asc.rb builds                     recent uploads and their status
#   ruby tools/asc.rb version 1.0.4              create the version (AFTER_APPROVAL)
#   ruby tools/asc.rb info                       push subtitle, privacy policy URL and category (the app's, both platforms)
#   ruby tools/asc.rb notes 1.0.4                push description/promo/keywords/URLs/whatsNew
#   ruby tools/asc.rb review 1.0.4 [file]        push the review notes; a file goes with them as an attachment
#   ruby tools/asc.rb shots 1.0.4 APP_IPHONE_67 dir/*.png   replace one screenshot set
#   ruby tools/asc.rb attach 1.0.4 9             attach build 9 to the version
#   ruby tools/asc.rb submit 1.0.4               send it for review
#   ruby tools/asc.rb cancel                     cancel whatever is in review
#
# The app has an iOS version and an Apple Vision Pro version. Add `vision` to version, notes, review,
# attach or submit for the Vision Pro one; `shots` takes it from the set (APP_APPLE_VISION_PRO).
#
# Only one version may sit in review at a time; `cancel` drops the current one to
# DEVELOPER_REJECTED, which is editable, so a build can be replaced without
# burning a version number.
#
# `notes` reads store/metadata.md — the release text lives in the repo and is
# never retyped. A new version's en-US localization does not reliably inherit
# anything, so all three fields go in one PATCH regardless.

require 'digest'
require 'jwt'
require 'json'
require 'net/http'
require 'uri'

# Your App Store Connect API key, from the environment.
KEY_ID = ENV.fetch('ASC_KEY_ID') { abort 'set ASC_KEY_ID' }
ISSUER = ENV.fetch('ASC_ISSUER_ID') { abort 'set ASC_ISSUER_ID' }
APP_ID = ENV.fetch('ASC_APP_ID', '6840424047')
KEY_PATH = File.expand_path(ENV.fetch('ASC_KEY_PATH', "~/.appstoreconnect/private_keys/AuthKey_#{KEY_ID}.p8"))
ROOT = File.expand_path('..', __dir__)
BASE = 'https://api.appstoreconnect.apple.com'
ARGV.delete('ios')
VISION = !ARGV.delete('vision').nil? || ARGV[2] == 'APP_APPLE_VISION_PRO'
PLATFORM = VISION ? 'VISION_OS' : 'IOS'

def token
  key = OpenSSL::PKey::EC.new(File.read(KEY_PATH))
  JWT.encode({ iss: ISSUER, exp: Time.now.to_i + 900, aud: 'appstoreconnect-v1' },
             key, 'ES256', { kid: KEY_ID, typ: 'JWT' })
end

def call(method, path, body = nil)
  uri = URI("#{BASE}#{path}")
  klass = { get: Net::HTTP::Get, post: Net::HTTP::Post,
            patch: Net::HTTP::Patch, delete: Net::HTTP::Delete }[method]
  req = klass.new(uri)
  req['Authorization'] = "Bearer #{token}"
  req['Content-Type'] = 'application/json'
  req.body = JSON.dump(body) if body
  res = Net::HTTP.start(uri.host, uri.port, use_ssl: true) { |h| h.request(req) }
  unless res.code.to_i.between?(200, 299)
    abort "#{method.to_s.upcase} #{path} -> #{res.code}\n#{res.body}"
  end
  res.body.to_s.empty? ? {} : JSON.parse(res.body)
end

def versions
  call(:get, "/v1/apps/#{APP_ID}/appStoreVersions?limit=20")['data']
end

# Uploads a file through the upload operations App Store Connect gave for it.
def upload(ops, bytes, path)
  ops.each do |op|
    uri = URI(op['url'])
    req = Net::HTTP.const_get(op['method'].capitalize).new(uri)
    op['requestHeaders'].each { |h| req[h['name']] = h['value'] }
    req.body = bytes[op['offset'], op['length']]
    res = Net::HTTP.start(uri.host, uri.port, use_ssl: true) { |h| h.request(req) }
    abort "upload #{path} -> #{res.code}" unless res.code.to_i.between?(200, 299)
  end
end

def version_for(str)
  v = versions.find { |x| x['attributes'].values_at('versionString', 'platform') == [str, PLATFORM] }
  abort "no #{PLATFORM} appStoreVersion #{str}" unless v
  v
end

# The release notes for one version, out of store/metadata.md. Old sections stay
# in the file as a record, so the heading has to be matched exactly.
def metadata_section(heading)
  md = File.read(File.join(ROOT, 'store', 'metadata.md'))
  m = md.match(/^## #{Regexp.escape(heading)}[^\n]*\n(.*?)(?=\n## |\z)/m)
  abort "no '## #{heading}' section in store/metadata.md" unless m
  m[1].strip
end

def section?(heading) = File.read(File.join(ROOT, 'store', 'metadata.md')).match?(/^## #{Regexp.escape(heading)}/)

# Apple Vision Pro has its own section where the file has one ("## Description (Vision Pro)").
def platform_section(heading)
  metadata_section(VISION && section?("#{heading} (Vision Pro)") ? "#{heading} (Vision Pro)" : heading)
end

case ARGV[0]
when 'state'
  versions.first(5).each do |v|
    a = v['attributes']
    puts format('%-8s %-10s %-22s %s', a['versionString'], a['platform'], a['appStoreState'], v['id'])
  end
  subs = call(:get, "/v1/apps/#{APP_ID}/reviewSubmissions?limit=5")['data']
  subs.each { |s| puts "review #{s['id']} #{s['attributes']['state']}" }

when 'builds'
  r = call(:get, "/v1/builds?filter[app]=#{APP_ID}&sort=-uploadedDate&limit=8&include=preReleaseVersion")
  pre = (r['included'] || []).to_h { |x| [x['id'], x['attributes']['platform']] }
  r['data'].each do |x|
    a = x['attributes']
    puts format('%-5s %-10s %-14s %s', a['version'], pre[x.dig('relationships', 'preReleaseVersion', 'data', 'id')],
                a['processingState'], a['uploadedDate'])
  end

when 'version'
  v = versions.find { |x| x['attributes'].values_at('versionString', 'platform') == [ARGV[1], PLATFORM] }
  if v
    puts "exists #{v['id']} #{v['attributes']['appStoreState']}"
  else
    r = call(:post, '/v1/appStoreVersions', {
               data: { type: 'appStoreVersions',
                       attributes: { platform: PLATFORM, versionString: ARGV[1],
                                     releaseType: 'AFTER_APPROVAL' },
                       relationships: { app: { data: { type: 'apps', id: APP_ID } } } }
             })
    puts "created #{r['data']['id']}"
  end

when 'notes'
  v = version_for(ARGV[1])
  loc = call(:get, "/v1/appStoreVersions/#{v['id']}/appStoreVersionLocalizations")['data']
             .find { |l| l['attributes']['locale'] == 'en-US' }
  call(:patch, "/v1/appStoreVersionLocalizations/#{loc['id']}", {
         data: { type: 'appStoreVersionLocalizations', id: loc['id'],
                 attributes: { description: platform_section('Description'),
                               promotionalText: platform_section('Promotional text'),
                               keywords: metadata_section('Keywords'),
                               supportUrl: metadata_section('Support URL'),
                               marketingUrl: metadata_section('Marketing URL') }
                             # App Store Connect refuses whatsNew on a platform's first version. Each later one needs its section.
                             .merge(versions.count { |x| x['attributes']['platform'] == PLATFORM } > 1 ? { whatsNew: metadata_section("What's New (#{ARGV[1]})") } : {}) }
       })
  puts "patched #{PLATFORM} #{loc['id']}"

when 'info'
  info = call(:get, "/v1/apps/#{APP_ID}/appInfos")['data'].find { |i| i['attributes']['state'] != 'READY_FOR_DISTRIBUTION' }
  abort 'no editable appInfo' unless info
  loc = call(:get, "/v1/appInfos/#{info['id']}/appInfoLocalizations")['data'].find { |l| l['attributes']['locale'] == 'en-US' }
  call(:patch, "/v1/appInfoLocalizations/#{loc['id']}", {
         data: { type: 'appInfoLocalizations', id: loc['id'],
                 attributes: { subtitle: metadata_section('Subtitle'), privacyPolicyUrl: metadata_section('Privacy policy URL') } }
       })
  call(:patch, "/v1/appInfos/#{info['id']}", {
         data: { type: 'appInfos', id: info['id'],
                 relationships: { primaryCategory: { data: { type: 'appCategories', id: metadata_section('Category') } } } }
       })
  puts "patched appInfo #{info['id']}"

when 'review'
  bytes = File.binread(ARGV[2]) if ARGV[2]   # first: an unreadable file must change nothing
  name = ARGV[2] && File.basename(ARGV[2])
  notes = metadata_section('Review notes')
  # The contact for App Review is a person's details, so it comes from the environment and never from the repo:
  # ASC_REVIEW_CONTACT="First,Last,email,phone" (the phone as +31…). App Store Connect refuses a change without one.
  keys = %i[contactFirstName contactLastName contactEmail contactPhone]
  v = version_for(ARGV[1])
  detail = call(:get, "/v1/appStoreVersions/#{v['id']}/appStoreReviewDetail")['data']
  c = ENV['ASC_REVIEW_CONTACT']&.split(',')&.map(&:strip)
  c = detail['attributes'].values_at(*keys.map(&:to_s)) if detail && (c.nil? || c.size != 4)
  abort 'set ASC_REVIEW_CONTACT="First,Last,email,+phone"' unless c && c.size == 4 && c.none?(&:nil?)
  contact = keys.zip(c).to_h.merge(demoAccountRequired: false)
  detail ||= call(:post, '/v1/appStoreReviewDetails', {
                    data: { type: 'appStoreReviewDetails', attributes: contact,
                            relationships: { appStoreVersion: { data: { type: 'appStoreVersions', id: v['id'] } } } }
                  })['data']
  # The file goes before the notes: notes that name an attachment ("attached (name.mp4)") must find it there.
  old = call(:get, "/v1/appStoreReviewDetails/#{detail['id']}/appStoreReviewAttachments")['data']
  named = notes[/attached \(([^)]+)\)/, 1]
  abort "the notes name #{named}: give that file" if named && named != name && old.none? { |a| a['attributes']['fileName'] == named }
  if name
    sum = Digest::MD5.hexdigest(bytes)
    # A rerun finds the same file from the run before and waits for it; it does not send a second copy.
    att = old.find do |a|
      a['attributes'].values_at('fileName', 'sourceFileChecksum') == [name, sum] && a['attributes'].dig('assetDeliveryState', 'state') != 'FAILED'
    end
    unless att
      att = call(:post, '/v1/appStoreReviewAttachments', {
                   data: { type: 'appStoreReviewAttachments', attributes: { fileName: name, fileSize: bytes.size },
                           relationships: { appStoreReviewDetail: { data: { type: 'appStoreReviewDetails', id: detail['id'] } } } }
                 })['data']
      upload(att['attributes']['uploadOperations'], bytes, ARGV[2])
      call(:patch, "/v1/appStoreReviewAttachments/#{att['id']}", {
             data: { type: 'appStoreReviewAttachments', id: att['id'], attributes: { uploaded: true, sourceFileChecksum: sum } }
           })
    end
    state = nil
    100.times do   # Apple can take a few minutes
      state = call(:get, "/v1/appStoreReviewAttachments/#{att['id']}")['data']['attributes']['assetDeliveryState']['state']
      break if %w[COMPLETE FAILED].include?(state)
      sleep 3
    end
    abort "#{name}: upload is #{state}; the earlier copy and the earlier notes stay" unless state == 'COMPLETE'
    # The old copy goes only when Apple has the new one.
    old.select { |a| a['attributes']['fileName'] == name && a['id'] != att['id'] }.each { |a| call(:delete, "/v1/appStoreReviewAttachments/#{a['id']}") }
    puts "#{name} attached"
  end
  call(:patch, "/v1/appStoreReviewDetails/#{detail['id']}", { data: { type: 'appStoreReviewDetails', id: detail['id'], attributes: contact.merge(notes: notes) } })
  puts "review notes on #{PLATFORM} #{detail['id']}"

when 'shots'
  # Replaces the set on this version only; the live version keeps its own copy.
  # Checked before anything is deleted. Deleted first because a set holds at most
  # 10, so a full set has no room for its replacements alongside it.
  files = ARGV[3..].sort
  abort 'no screenshots given' if files.empty?
  abort 'a set holds at most 10' if files.size > 10
  files.each { |f| abort "not a PNG: #{f}" unless File.file?(f) && File.binread(f, 4) == "\x89PNG".b }
  v = version_for(ARGV[1])
  loc = call(:get, "/v1/appStoreVersions/#{v['id']}/appStoreVersionLocalizations")['data']
             .find { |l| l['attributes']['locale'] == 'en-US' }
  sets = call(:get, "/v1/appStoreVersionLocalizations/#{loc['id']}/appScreenshotSets")['data']
  set = sets.find { |s| s['attributes']['screenshotDisplayType'] == ARGV[2] }
  set ||= call(:post, '/v1/appScreenshotSets', {
                 data: { type: 'appScreenshotSets',
                         attributes: { screenshotDisplayType: ARGV[2] },
                         relationships: { appStoreVersionLocalization: {
                           data: { type: 'appStoreVersionLocalizations', id: loc['id'] } } } }
               })['data']
  call(:get, "/v1/appScreenshotSets/#{set['id']}/appScreenshots")['data'].each do |s|
    call(:delete, "/v1/appScreenshots/#{s['id']}")
  end
  files.each do |path|
    bytes = File.binread(path)
    shot = call(:post, '/v1/appScreenshots', {
                  data: { type: 'appScreenshots',
                          attributes: { fileName: File.basename(path), fileSize: bytes.size },
                          relationships: { appScreenshotSet: {
                            data: { type: 'appScreenshotSets', id: set['id'] } } } }
                })['data']
    upload(shot['attributes']['uploadOperations'], bytes, path)
    call(:patch, "/v1/appScreenshots/#{shot['id']}", {
           data: { type: 'appScreenshots', id: shot['id'],
                   attributes: { uploaded: true, sourceFileChecksum: Digest::MD5.hexdigest(bytes) } }
         })
    puts "#{File.basename(path)} uploaded"
  end
  # Apple processes after the commit, and a bad image only fails here. Rerunning
  # with good files replaces the set; the live version keeps its own copy.
  40.times do
    states = call(:get, "/v1/appScreenshotSets/#{set['id']}/appScreenshots")['data']
             .to_h { |x| [x['attributes']['fileName'], x['attributes']['assetDeliveryState']['state']] }
    failed = states.select { |_, st| st == 'FAILED' }.keys
    abort "Apple rejected #{failed.join(', ')}: fix them and rerun shots" unless failed.empty?
    if states.size == files.size && states.values.all?('COMPLETE')
      puts "#{states.size} screenshots processed"
      exit
    end
    sleep 5
  end
  abort 'screenshots still processing after 200 s: check before submitting'

when 'attach'
  v = version_for(ARGV[1])
  build = call(:get, "/v1/builds?filter[app]=#{APP_ID}&filter[version]=#{ARGV[2]}&filter[preReleaseVersion.platform]=#{PLATFORM}")['data'].first
  abort "no build #{ARGV[2]}" unless build
  abort "build #{ARGV[2]} is #{build['attributes']['processingState']}" \
    unless build['attributes']['processingState'] == 'VALID'
  call(:patch, "/v1/appStoreVersions/#{v['id']}/relationships/build",
       { data: { type: 'builds', id: build['id'] } })
  puts "attached #{PLATFORM} build #{ARGV[2]} (#{build['id']})"

when 'submit'
  v = version_for(ARGV[1])
  detail = call(:get, "/v1/appStoreVersions/#{v['id']}/appStoreReviewDetail")['data']
  abort 'no review contact: run `review` with ASC_REVIEW_CONTACT set first' unless detail&.dig('attributes', 'contactEmail')
  if (named = detail['attributes']['notes'].to_s[/attached \(([^)]+)\)/, 1])
    files = call(:get, "/v1/appStoreReviewDetails/#{detail['id']}/appStoreReviewAttachments")['data']
    abort "the review notes name #{named}, and it is not attached" unless files.any? { |a| a['attributes']['fileName'] == named && a['attributes']['assetDeliveryState']['state'] == 'COMPLETE' }
  end
  # A refused attempt leaves its empty submission open, and only one may exist.
  sub = call(:get, "/v1/apps/#{APP_ID}/reviewSubmissions?limit=10")['data']
        .find { |s| s['attributes'].values_at('state', 'platform') == ['READY_FOR_REVIEW', PLATFORM] }
  sub ||= call(:post, '/v1/reviewSubmissions', {
                 data: { type: 'reviewSubmissions', attributes: { platform: PLATFORM },
                         relationships: { app: { data: { type: 'apps', id: APP_ID } } } }
               })['data']
  call(:post, '/v1/reviewSubmissionItems', {
         data: { type: 'reviewSubmissionItems',
                 relationships: {
                   reviewSubmission: { data: { type: 'reviewSubmissions', id: sub['id'] } },
                   appStoreVersion: { data: { type: 'appStoreVersions', id: v['id'] } }
                 } }
       })
  r = call(:patch, "/v1/reviewSubmissions/#{sub['id']}",
           { data: { type: 'reviewSubmissions', id: sub['id'],
                     attributes: { submitted: true } } })
  puts "submitted #{sub['id']} -> #{r['data']['attributes']['state']}"

when 'cancel'
  subs = call(:get, "/v1/apps/#{APP_ID}/reviewSubmissions?limit=10")['data']
  open = subs.find { |s| %w[WAITING_FOR_REVIEW IN_REVIEW READY_FOR_REVIEW].include?(s['attributes']['state']) }
  abort 'nothing in review' unless open
  r = call(:patch, "/v1/reviewSubmissions/#{open['id']}",
           { data: { type: 'reviewSubmissions', id: open['id'],
                     attributes: { canceled: true } } })
  puts "cancelled #{open['id']} -> #{r['data']['attributes']['state']}"

else
  abort File.read(__FILE__).lines[2..31].join
end
