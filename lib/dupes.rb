# frozen_string_literal: true
# Поиск одинаковых файлов по содержимому: размер → начало и конец файла → SHA-256 целиком.
require 'digest/sha2' # не просто digest: иначе сборка не увидит sha2 и не положит его в программу
require_relative 'user_files'

class DupeFinder
  EDGE = 64 * 1024
  CHUNK = 1024 * 1024
  # части программ: одинаковые библиотеки лежат рядом со своими программами, удалять их нельзя
  PROGRAM_PARTS = %w[dll sys so ocx drv node pak pyd lib jar].freeze

  # exe вне Загрузок — это сама программа, а не её установщик
  def self.program_part?(path)
    ext = File.extname(path).delete('.').downcase
    PROGRAM_PARTS.include?(ext) || (%w[exe com].include?(ext) && !path.match?(UserFiles::DOWNLOADS))
  end

  attr_reader :groups, :stage, :error

  def initialize(root, min_size: 1024 * 1024, installed: nil)
    @root = root
    @min = min_size
    @installed = installed
    @groups = []
    @stage = 'Собираю список файлов…'
    @cancel = false
  end

  def cancel! = (@cancel = true)
  def cancelled? = @cancel

  # groups — массив групп, в каждой от двух одинаковых файлов (UserFiles::Item); больше всего лишнего — первыми
  def run
    by_size = Hash.new { |h, k| h[k] = [] }
    UserFiles.each(@root, installed: @installed || UserFiles.install_dirs) do |node, path|
      break if @cancel
      next if node.size < @min || self.class.program_part?(path)

      by_size[node.size] << [node, path]
    end
    cand = by_size.values.select { |l| l.size > 1 }.filter_map do |list|
      break [] if @cancel

      items = distinct(list.filter_map { |node, path| UserFiles.item(node, path) })
      items if items.size > 1
    end
    @total = cand.sum { |l| l.sum(&:size) }
    @read = 0
    found = cand.sort_by { |l| -l[0].size }.flat_map do |items|
      break [] if @cancel

      split(items) { |i| edges(i) }.flat_map { |g| split(g) { |i| full(i) } }
    end
    @groups = found.sort_by { |g| -g[0].size * (g.size - 1) } unless @cancel
    @groups.each_with_index { |g, n| g.each { |i| i.group = n + 1 } }
  rescue StandardError => e
    @error = e
  end

  # Какой файл оставить: не из Загрузок и временных папок, с самым коротким путём
  def self.keeper(group)
    group.min_by { |i| [i.path.match?(/\\(Downloads|Загрузки|Temp|Tmp)\\/i) ? 1 : 0, i.path.size, i.path] }
  end

  def self.wasted(groups) = groups.sum { |g| g[0].size * (g.size - 1) }

  private

  # Жёсткие ссылки — это один и тот же файл на диске, а не копия
  def distinct(items)
    items.uniq do |i|
      st = File.stat(i.path)
      st.ino.zero? ? i.path : [st.dev, st.ino]
    rescue SystemCallError
      i.path
    end
  end

  def split(items)
    items.group_by { |i| yield(i) }.filter_map { |k, g| g if k && g.size > 1 }
  end

  def edges(item)
    return nil if @cancel

    File.open(item.path, 'rb') do |f|
      head = f.read(EDGE)
      f.seek([item.size - EDGE, 0].max)
      Digest::SHA256.digest(head.to_s + f.read(EDGE).to_s)
    end
  rescue SystemCallError, IOError
    nil
  end

  def full(item)
    d = Digest::SHA256.new
    buf = +''
    File.open(item.path, 'rb') do |f|
      while f.read(CHUNK, buf)
        return nil if @cancel

        d << buf
        @read += buf.bytesize
        @stage = "Сравниваю содержимое: #{(@read * 100 / [@total, 1].max).clamp(0, 100)}% — #{item.path}"
      end
    end
    # файл изменился, пока читали — не сравниваем
    UserFiles.same?(item) ? d.digest : nil
  rescue SystemCallError, IOError
    nil
  end
end
