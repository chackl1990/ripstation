# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../app/rip_progress'

class RipProgressTest < Minitest::Test
  def setup
    @progress = RipStation::RipProgress.new
  end

  def report(time, **update)
    @progress.update(update, time.to_f)
    @progress.snapshot(time)
  end

  def test_first_sample_countdown_and_weighting_follow_progress_not_output_bitrate
    report(0, phase: 'Saving MKV titles', percent: 0, bytes: 0)
    assert_nil report(9, percent: 9, bytes: 10_000_000)[:eta]
    assert_equal 90, report(10, percent: 10, bytes: 10_000_001)[:eta]
    assert_equal 88, @progress.snapshot(12)[:eta]
    assert_equal 84, report(16, percent: 24, bytes: 50_000_000)[:eta]
    # The intervals advanced by 10 and 20 points. The latter counts twice.
    assert_equal 42, report(20, percent: 30, bytes: 50_000_000)[:eta]
    assert_equal 40, report(22, display_title: 'Album')[:eta]
    assert_nil report(25, percent: 100)[:eta]
  end

  def test_five_minute_window_drops_old_intervals_and_is_independent_of_poll_frequency
    report(0, phase: 'Imaging', percent: 0)
    report(10, percent: 30)
    1.upto(29) do |interval|
      start = 10 * interval
      10.times { |offset| @progress.snapshot(start + offset) }
      report(start + 10, percent: 30 + interval)
    end
    assert_operator @progress.snapshot(300)[:eta], :<, 410
    assert_equal 400, report(310, percent: 60)[:eta]
  end

  def test_irregular_progress_uses_elapsed_time_and_not_the_number_of_updates
    report(11.5, phase: 'Reading', percent: 0)
    assert_equal 88, report(23.5, percent: 12)[:eta]
    assert_equal 65, report(46.5, percent: 35)[:eta]
    assert_equal 61, report(50.5, percent: 35)[:eta]
    assert_equal 60, report(51.5, percent: 40)[:eta]
  end

  def test_stalled_reads_regressions_and_reconnects_drop_old_estimates
    report(0, phase: 'Imaging', percent: 0, bytes: 0)
    assert_equal 1_000, report(10, percent: 10, bytes: 10_000)[:speed]
    report(32, percent: 10, bytes: 10_000)
    assert_nil @progress.snapshot(40)[:eta]
    assert_equal 0, @progress.snapshot(40)[:speed]
    assert_nil report(67, percent: 11, bytes: 11_000)[:eta]
    assert_equal 435, report(77, percent: 13)[:eta]
    assert_nil report(78, percent: 5)[:eta]
    assert_equal 85, report(88, percent: 15)[:eta]
    assert_nil report(89, phase: 'Reconnecting to NAS', percent: 10, bytes: 10_000)[:eta]
    assert_nil report(180, phase: 'Imaging', percent: 10, bytes: 10_000)[:eta]
    # Confirmed NAS segments share a phase. A new checkpoint is not a new job.
    assert_equal 170, report(190, phase: 'Imaging', percent: 15, bytes: 15_000)[:eta]
    assert_nil report(192, phase: 'Verifying size')[:eta]
  end

  def test_two_titles_read_bytes_and_encoded_frames_have_independent_rates
    read = { kind: :read_3d, total: 1_000, later: { read_3d: 2_000, encode_3d: 3_600 } }
    report(0, phase: 'Read one', timing: read, position: 0)
    first = report(10, position: 500, percent: 7.5)
    assert_equal 10, first[:eta]
    assert first[:eta_step], 'There is no encoder measurement yet'
    report(20, position: 1_000, percent: 15)
    encode = { kind: :encode_3d, total: 1_200, later: { read_3d: 2_000, encode_3d: 2_400 } }
    assert_nil report(21, phase: 'Encode one', timing: encode, position: 0)[:eta]
    result = report(31, position: 100, percent: 18)
    # 110 s for this encode, then 40 s reading and 240 s encoding the next title.
    assert_equal 390, result[:eta]
    refute result[:eta_step]
    assert_equal 110, report(31, position: 100, remaining_work: { read_3d: 0, encode_3d: 0 })[:eta]
    assert_equal 390, report(31, position: 100, remaining_work: { read_3d: 2_000, encode_3d: 2_400 })[:eta]
    assert_nil report(141, phase: 'Verifying')[:eta]
    report(146, phase: 'Read two', timing: read.merge(total: 2_000, later: { encode_3d: 2_400 }), position: 0)
    assert_equal 250, report(156, position: 1_000)[:eta]
  end

  def test_new_pass_and_reencoding_reset_even_when_labels_do_not_change
    work = { kind: [:audio_read, 4], total: 100, later: { [:audio_read, 4] => 200 } }
    report(0, phase: 'Read', timing: work, position: 0)
    assert_equal 290, report(10, percent: 2, position: 10)[:eta]
    assert_nil report(20, phase: 'Read', timing: work, position: 0)[:eta]
    assert_equal 140, report(30, percent: 28, position: 20)[:eta]
    report(31, phase: 'Encoding tracks', timing: { total: 1500 }, position: 0)
    assert_equal 40, report(41, percent: 92, position: 300)[:eta]
    assert_nil report(43, phase: 'Encoding tracks', timing: { total: 1500 }, position: 0)[:eta]
    assert_nil report(50, percent: 91, position: 150)[:eta]
    assert_equal 90, report(53, percent: 91, position: 150)[:eta]
  end
end
