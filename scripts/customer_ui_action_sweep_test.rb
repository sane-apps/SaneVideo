#!/usr/bin/env ruby
# frozen_string_literal: true

# Regression test (17 Dec 2026): customer_ui_sweep launches one SaneVideo before this
# runner, and the runner refused that one copy, so the sweep could never pass.
require 'minitest/autorun'
require 'tmpdir'
require_relative 'customer_ui_action_sweep'

class CustomerUIActionSweepScreenshotTest < Minitest::Test
  SWEEP = SaneVideoCustomerUIActionSweep
  FIRST, SECOND = SWEEP::SCREENSHOT_BY_ACTION.keys.first(2)
  ICON = File.join(SWEEP::PROJECT_ROOT, 'SaneVideo/Assets.xcassets/AppIcon.appiconset/icon_512x512.png')

  def setup
    @root = Dir.mktmpdir('sanevideo-shots-')
    FileUtils.mkdir_p(File.dirname(path(FIRST)))
  end

  def teardown
    assert system('trash', @root)
  end

  def path(id)
    File.join(@root, SWEEP::SCREENSHOT_BY_ACTION.fetch(id))
  end

  def capture(id, changes = {})
    FileUtils.cp(ICON, path(id))
    note = { action_id: id, version: '1.1.5', build: 1110, shows: 'Test icon', clicked: 'None',
             captured_at: Time.now.utc.iso8601, sha256: Digest::SHA256.file(path(id)).hexdigest }
    File.write(path(id).sub(/\.png\z/, '.json'), JSON.generate(note.merge(changes)))
  end

  def check(*ids)
    sweep = SWEEP.new
    sweep.instance_variable_set(:@action_ids, ids)
    sweep.send(:assign_unique_screenshots!, @root)
  end

  def test_unrelated_png_cannot_replace_missing_action
    FileUtils.cp(ICON, File.join(@root, 'outputs/customer-ui/unrelated.png'))
    assert_includes assert_raises(RuntimeError) { check(FIRST) }.message, FIRST
  end

  def test_each_action_needs_unique_readable_pixels
    capture(FIRST)
    assert_equal [FIRST], check(FIRST)
    capture(SECOND)
    assert_includes assert_raises(RuntimeError) { check(FIRST, SECOND) }.message, "#{SECOND}: duplicate"
    File.binwrite(path(FIRST), 'broken')
    assert_includes assert_raises(RuntimeError) { check(FIRST) }.message, "#{FIRST}: missing or unreadable"
  end

  def test_requires_matching_note
    [{ build: 1106 }, { version: '1.1.2' }, { action_id: SECOND }, { sha256: 'wrong' },
     { shows: '' }, { clicked: ' ' }, { captured_at: 'invalid' }].each do |changes|
      capture(FIRST, changes)
      assert_includes assert_raises(RuntimeError) { check(FIRST) }.message, FIRST
    end
  end
end

class CustomerUIActionSweepInstanceTest < Minitest::Test
  def test_no_running_copy_is_fine
    assert_nil SaneVideoCustomerUIActionSweep.competing_instance_issue(0)
  end

  def test_the_one_copy_the_sweep_launched_is_fine
    assert_nil SaneVideoCustomerUIActionSweep.competing_instance_issue(1)
  end

  def test_extra_copies_are_refused
    assert_match(/already running \(2\)/, SaneVideoCustomerUIActionSweep.competing_instance_issue(2))
  end
end
