# frozen_string_literal: true

require_relative "test_helper"
require "tmpdir"

class GenerationTransactionLockTest < Minitest::Test
  def test_lock_wait_cancellation_fails_closed_without_sleeping
    Dir.mktmpdir("ibex-lock") do |directory|
      parser = File.join(directory, "parser.rb")
      artifacts = Ibex::ArtifactSet.new
      artifacts.add(kind: :parser, path: parser, content: "generated")
      original_new = File.method(:new)
      sleeps = 0
      factory = lambda do |*arguments, **keywords|
        lock = original_new.call(*arguments, **keywords)
        original_flock = File.instance_method(:flock).bind(lock)
        lock.define_singleton_method(:flock) do |operation|
          operation.anybits?(File::LOCK_NB) ? false : original_flock.call(operation)
        end
        lock
      end

      File.stub(:new, factory) do
        assert_raises(Ibex::GenerationTransaction::SourceChanged) do
          Ibex::GenerationTransaction.new(
            artifacts,
            stability_check: -> { false },
            lock_sleeper: ->(_seconds) { sleeps += 1 }
          ).commit
        end
      end

      assert_equal 0, sleeps
      refute File.exist?(parser)
    end
  end

  def test_a_finished_generation_leaves_only_its_output
    Dir.mktmpdir("ibex-lock") do |directory|
      2.times { |index| generate(File.join(directory, "parser.rb"), "generated #{index}") }

      assert_equal ["parser.rb"], Dir.children(directory)
      assert_equal "generated 1", File.read(File.join(directory, "parser.rb"))
    end
  end

  def test_a_lock_that_another_generation_holds_is_not_removed
    Dir.mktmpdir("ibex-lock") do |directory|
      path = lock_path(File.join(directory, "parser.rb"))
      File.open(path, File::RDWR | File::CREAT) do |held|
        held.flock(File::LOCK_EX)
        assert_raises(Ibex::GenerationTransaction::SourceChanged) do
          generate(File.join(directory, "parser.rb"), "generated", stability_check: -> { false })
        end
      end

      assert_equal [File.basename(path)], Dir.children(directory)
    end
  end

  def test_a_waiter_opens_a_new_lock_after_the_owner_removes_the_old_one
    Dir.mktmpdir("ibex-lock") do |directory|
      path = lock_path(File.join(directory, "parser.rb"))
      held = File.new(path, File::RDWR | File::CREAT)
      held.flock(File::LOCK_EX)
      release = lambda do |_seconds|
        File.unlink(path)
        held.close
      end
      generate(File.join(directory, "parser.rb"), "generated", lock_sleeper: release)

      assert_equal ["parser.rb"], Dir.children(directory)
    end
  end

  def test_the_backup_of_another_generation_is_not_a_hard_link_error
    Dir.mktmpdir("ibex-lock") do |directory|
      parser = File.join(directory, "parser.rb")
      backup = File.join(directory, "backup")
      File.write(parser, "old")
      File.link(parser, backup)
      held = File.new(lock_path(parser), File::RDWR | File::CREAT)
      held.flock(File::LOCK_EX)
      finish = lambda do |_seconds|
        File.unlink(backup)
        held.close
      end
      generate(parser, "generated", lock_sleeper: finish)

      assert_equal "generated", File.read(parser)
    end
  end

  def test_concurrent_generations_never_share_the_lock
    skip "fork is not available" unless Process.respond_to?(:fork)

    Dir.mktmpdir("ibex-lock") do |directory|
      counter = File.join(directory, "counter")
      File.write(counter, "0")
      pids = Array.new(4) { fork { exit!(count_under_lock(directory, counter, 25)) } }

      assert(pids.map { |pid| Process.wait2(pid).last.success? }.all?)
      assert_equal "100", File.read(counter)
      assert_equal %w[counter parser.rb], Dir.children(directory).sort
    end
  end

  private

  def generate(path, content, **options)
    artifacts = Ibex::ArtifactSet.new
    artifacts.add(kind: :parser, path: path, content: content)
    Ibex::GenerationTransaction.new(artifacts, **options).commit
  end

  def lock_path(target)
    digest = Digest::SHA256.hexdigest(File.join(File.realpath(File.dirname(target)), File.basename(target)))
    File.join(File.realpath(File.dirname(target)), ".ibex-generation-#{digest.slice(0, 16)}.lock")
  end

  # Counts while this process has a staged file, so two processes under the lock at once would lose a count.
  def count_under_lock(directory, counter, times)
    times.times do
      counted = false
      count = lambda do
        unless counted || Dir.glob(File.join(directory, ".ibex-generation-#{Process.pid}-*.stage")).empty?
          counted = true
          value = File.read(counter).to_i
          sleep(0.001)
          File.write(counter, (value + 1).to_s)
        end
        true
      end
      generate(File.join(directory, "parser.rb"), "generated",
               stability_check: count, lock_sleeper: ->(_seconds) { sleep(0.0005) })
      return 1 unless counted
    end
    0
  end
end
