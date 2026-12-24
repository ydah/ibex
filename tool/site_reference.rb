# frozen_string_literal: true

require "erb"
require "fileutils"
require "rdoc"
require "rdoc/markdown"
require "tmpdir"
require_relative "../lib/ibex/version"

module Ibex
  module SiteReference
    ROOT = File.expand_path("..", __dir__)
    SOURCE = File.join(ROOT, "site/reference")
    CLASSES = %w[error location rake_task runtime/parser runtime/resource_limits].map { |name| "lib/ibex/#{name}.rb" }
    RBS_ANNOTATION = /^ *# @rbs .*\n(?: *#  +.*\n)*/

    class Manual < RDoc::Markup::ToHtml
      Section = Struct.new(:id, :text, :number, :children)

      def initialize
        super
        @chapters = []
      end

      def accept_heading(heading)
        text = to_html(heading.text)
        case heading.level
        when 1 then @title = text
        when 2 then add_section(heading, text, @chapters, (@chapters.size + 1).to_s)
        when 3
          sections = @chapters.last.children
          add_section(heading, text, sections, "#{@chapters.size}.#{sections.size + 1}")
        else super
        end
      end

      def render
        @body = RDoc::Markdown.parse(File.read(File.join(SOURCE, "manual.md"))).accept(self)
        ERB.new(File.read(File.join(SOURCE, "manual.html.erb")), trim_mode: "-").result(binding)
      end

      private

      def add_section(heading, text, sections, number)
        section = Section.new(heading.label, text, number, [])
        sections << section
        @res << %(<h#{heading.level} id="#{section.id}">#{link(section)}</h#{heading.level}>)
      end

      def link(section)
        %(<a href="##{section.id}"><span class="secno">#{section.number}</span>#{section.text}</a>)
      end
    end

    module_function

    def build(output)
      Dir.mktmpdir("ibex-rdoc") do |directory|
        html = File.join(directory, "html")
        copy_sources(directory)
        Dir.chdir(directory) do
          RDoc::RDoc.new.document(["--quiet", "--op", html, "--title", "Ibex Documentation", "--markup", "markdown",
                                   "--main", "Index.md", "Index.md", *CLASSES])
        end
        File.write(File.join(html, "manual.html"), Manual.new.render)
        Dir[File.join(html, "**/*.html")].each { |page| finish_page(page, page.delete_prefix("#{html}/")) }
        FileUtils.rm_f(File.join(html, "created.rid"))
        FileUtils.cp_r("#{html}/.", output)
      end
    end

    # RDoc has no equivalent of YARD's --hide-tag, so it would print RBS annotations as prose.
    def copy_sources(directory)
      FileUtils.cp(File.join(SOURCE, "Index.md"), directory)
      CLASSES.each do |path|
        copy = File.join(directory, path)
        FileUtils.mkdir_p(File.dirname(copy))
        File.write(copy, File.read(File.join(ROOT, path)).gsub(RBS_ANNOTATION, ""))
      end
    end

    def finish_page(page, path)
      up = "../" * path.count("/")
      canonical = "https://ydah.github.io/ibex/#{path.delete_suffix('index.html')}"
      head = %(<link rel="canonical" href="#{canonical}"><link rel="icon" href="#{up}favicon.svg" type="image/svg+xml">)
      html = File.read(page).gsub('href="https://ydah.github.io/ibex/', %(href="#{up.empty? ? './' : up}))
      File.write(page, html.sub("<head>") { "<head>#{head}" })
    end
  end
end
