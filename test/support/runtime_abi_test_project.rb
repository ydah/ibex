# frozen_string_literal: true

require "fileutils"
require "bundler"
require "json"
require "open3"
require "tmpdir"

module RuntimeABITestProject
  PROJECT_ROOT = File.expand_path("../..", __dir__)
  COPY_PATHS = %w[.github docs lib schema sig test tool Rakefile ibex.gemspec ibex-runtime.gemspec].freeze

  class << self
    # Copies the project and commits it once per process, because the tests need many identical copies.
    def template
      @template ||= Dir.mktmpdir("ibex-runtime-abi-template").tap do |directory|
        Minitest.after_run { FileUtils.rm_rf(directory) }
        tree = File.join(directory, "tree")
        FileUtils.mkdir_p(tree)
        COPY_PATHS.each { |path| FileUtils.cp_r(File.join(PROJECT_ROOT, path), File.join(tree, path)) }
        create_repository(tree)
        FileUtils.mv(File.join(tree, ".git"), File.join(directory, "repository"))
      end
    end

    def copy_directory(source, target)
      return if system("cp", "-R", "#{source}/.", target)

      raise "cannot copy #{source} to #{target}"
    end

    def git!(root, *arguments)
      stdout, stderr, status = Open3.capture3("git", *arguments, chdir: root)
      raise "git #{arguments.join(' ')} failed: #{stderr}" unless status.success?

      stdout
    end

    private

    def create_repository(root)
      git!(root, "init", "-q")
      git!(root, "config", "gc.auto", "0")
      git!(root, "config", "gc.writeCommitGraph", "false")
      git!(root, "config", "maintenance.auto", "false")
      git!(root, "config", "user.email", "abi-test@example.invalid")
      git!(root, "config", "user.name", "ABI Test")
      git!(root, "add", "-A")
      git!(root, "commit", "-q", "-m", "base")
      git!(root, "repack", "-q", "-a", "-d")
    end
  end

  def with_runtime_abi_root
    Dir.mktmpdir("ibex-runtime-abi") do |root|
      RuntimeABITestProject.copy_directory(File.join(RuntimeABITestProject.template, "tree"), root)
      yield root
    ensure
      # Git may leave transient object files behind while the temporary
      # repository is being removed. Remove the repository first so
      # Dir.mktmpdir does not race that cleanup.
      FileUtils.rm_rf(File.join(root, ".git"))
    end
  end

  def verify_runtime_abi(root)
    Ibex::Quality::RuntimeABI.new(root: root).verify!
  end

  def verify_runtime_event(root, event:, changed_paths:)
    Ibex::Quality::RuntimeABI.new(
      root: root, event_path: event, event_name: "pull_request", changed_paths: changed_paths
    ).verify!
  end

  def capture_runtime_abi_subprocess(environment, *command, chdir:)
    Bundler.with_unbundled_env { Open3.capture3(environment, *command, chdir: chdir) }
  end

  def fixture_event_copy(root, name = "pull_request.json")
    sha = ensure_runtime_abi_git(root)
    source = File.join(root, "test/fixtures/runtime_abi", name)
    target = File.join(root, "event.json")
    FileUtils.cp(source, target)
    rewrite_event_shas(target, sha, sha)
    target
  end

  def ensure_runtime_abi_git(root)
    return git_runtime_abi!(root, "rev-parse", "HEAD").strip if File.directory?(File.join(root, ".git"))

    repository = File.join(root, ".git")
    FileUtils.mkdir_p(repository)
    RuntimeABITestProject.copy_directory(File.join(RuntimeABITestProject.template, "repository"), repository)
    git_runtime_abi!(root, "add", "-A")
    git_runtime_abi!(root, "commit", "-q", "--amend", "-m", "base")
    git_runtime_abi!(root, "rev-parse", "HEAD").strip
  end

  def rewrite_event_shas(path, base, head)
    document = JSON.parse(File.binread(path))
    pull_request = document.fetch("pull_request")
    pull_request.fetch("base")["sha"] = base
    pull_request.fetch("head")["sha"] = head
    File.binwrite(path, JSON.pretty_generate(document))
  end

  def rewrite_event_body(path, before, after)
    document = JSON.parse(File.binread(path))
    body = document.fetch("pull_request").fetch("body")
    raise "event body text not found: #{before}" unless body.include?(before)

    document.fetch("pull_request")["body"] = body.sub(before, after)
    File.binwrite(path, JSON.pretty_generate(document))
  end

  def replace_project_text(root, relative, before, after)
    path = File.join(root, relative)
    source = File.binread(path)
    raise "fixture text not found: #{before}" unless source.include?(before)

    File.binwrite(path, source.sub(before, after))
  end

  def git_runtime_abi!(root, *arguments)
    RuntimeABITestProject.git!(root, *arguments)
  end
end
