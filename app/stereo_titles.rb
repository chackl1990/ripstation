# frozen_string_literal: true

module RipStation
  # Claim, skip and verification share one lock. A delayed request must
  # never stop the next title or remove a file that has passed verification.
  class StereoTitles
    class Skip < StandardError; end

    def initialize(plans, excluded, timing: nil, review: nil)
      @lock = Mutex.new
      @timing = timing
      @plans = plans
      @titles = plans.to_h do |plan|
        [plan.title, { name: plan.title, seconds: plan.seconds, chapters: plan.chapters.size,
                       segments: plan.segments, state: 'pending', selected: true }]
      end
      @excluded = excluded.map(&:dup)
      review&.annotate(@titles, @excluded)
    end

    def snapshot
      @lock.synchronize { (@titles.values.map(&:dup) + @excluded).sort_by { |row| row[:name] } }
    end

    def select(name, selected)
      @lock.synchronize do
        row = @titles[name]
        raise Problem, 'Only pending playlists can be changed' unless row && row[:state] == 'pending'
        row[:selected] = selected
        @remaining = nil
      end
    end

    def claim(name)
      @lock.synchronize do
        row = @titles.fetch(name)
        selected = row.delete(:selected)
        @remaining = nil
        row[:state] = selected ? 'running' : 'skipped'
        @current = selected ? row : nil
        selected
      end
    end

    def skip(name)
      @lock.synchronize do
        unless @current && @current[:name] == name && @current[:state] == 'running'
          raise Problem, 'This title is no longer running'
        end
        @current[:state] = 'skipping'
      end
    end

    def check_skip!(verified: false, warning: nil, incomplete: false)
      @lock.synchronize do
        raise Skip if @current[:state] == 'skipping'
        if verified
          @current[:state] = warning ? 'damaged' : 'completed'
          @current[:error] = warning if warning
          @current[:incomplete] = true if incomplete
        end
      end
    end

    def interrupted(error)
      @lock.synchronize do
        if @current[:state] == 'skipping'
          @current[:state] = 'skipped'
        else
          @current[:error] = error
          @current[:state] = 'failed'
        end
      end
    end

    # Reuse the same totals across progress callbacks until a selection or
    # claim changes. Only the worker computes totals, never the web request.
    def remaining
      @lock.synchronize do
        @remaining ||= begin
          pending = @plans.select { |p| @titles.fetch(p.title)[:selected] }
          seconds = pending.sum(&:seconds)
          if @timing
            { seconds: seconds, @timing => seconds }.freeze
          else
            { seconds: seconds, read_3d: pending.sum(&:bytes), encode_3d: pending.sum(&:frames) }.freeze
          end
        end
      end
    end
  end
end
