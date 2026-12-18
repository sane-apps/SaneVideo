#!/usr/bin/env ruby
# frozen_string_literal: true

# Regression test (17 Dec 2026): customer_ui_sweep launches one SaneVideo before this
# runner, and the runner refused that one copy, so the sweep could never pass.
require 'minitest/autorun'
require_relative 'customer_ui_action_sweep'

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
