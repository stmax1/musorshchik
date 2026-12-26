# frozen_string_literal: true
# «Что выросло»: после каждого полного сканирования запоминаем размеры папок и сравниваем с прошлыми.
# Файлы: %LOCALAPPDATA%\Musorshchik\snapshots\<ключ пути>-<режим>-<время>.tsv; внутри «размер<TAB>путь».
require 'fileutils'
require 'zlib'
require_relative 'fs_tree'

module Snapshots
  MB = 1024 * 1024
  MIN_DIR = 10 * MB   # папки меньше не запоминаем
  MIN_DELTA = 20 * MB # изменения меньше не показываем
  KEEP = 60

  Snap = Struct.new(:file, :time, :size, keyword_init: true)
  Change = Struct.new(:path, :before, :after, :delta, keyword_init: true)

  def self.dir = File.join(ENV['LOCALAPPDATA'].to_s, 'Musorshchik', 'snapshots')

  # Быстрый режим считает размеры чуть иначе (жёсткие ссылки один раз), поэтому режимы не смешиваем
  def self.key(path, fast)
    "#{format('%08x', Zlib.crc32(path.downcase.chomp('\\')))}-#{fast ? 'mft' : 'dir'}"
  end

  def self.sizes(root)
    out = { root.path => root.size }
    stack = [[root, root.path]]
    until stack.empty?
      n, path = stack.pop
      base = path.end_with?('\\') ? path : "#{path}\\"
      n.children.each do |c|
        next unless c.dir? && c.size >= MIN_DIR

        p = base + c.name
        out[p] = c.size
        stack << [c, p]
      end
    end
    out
  end

  def self.save(root, fast, now: Time.now)
    FileUtils.mkdir_p(dir)
    file = File.join(dir, "#{key(root.path, fast)}-#{now.strftime('%Y%m%d%H%M%S')}.tsv")
    tmp = "#{file}.tmp"
    File.write(tmp, sizes(root).map { |p, s| "#{s}\t#{p.tr("\t\r\n", ' ')}\n" }.join, mode: 'wb', encoding: 'UTF-8')
    File.rename(tmp, file)
    prune(root.path, fast, now)
    file
  end

  # Прошлые снимки этой папки, свежие первыми
  def self.list(path, fast)
    Dir.children(dir).filter_map do |n|
      next unless n =~ /\A#{key(path, fast)}-(\d{4})(\d\d)(\d\d)(\d\d)(\d\d)(\d\d)\.tsv\z/

      time = Time.local(*Regexp.last_match.captures.map(&:to_i))
      Snap.new(file: File.join(dir, n), time: time)
    end.sort_by(&:time).reverse
  rescue SystemCallError
    []
  end

  def self.load(file)
    File.foreach(file, encoding: 'UTF-8', chomp: true).to_h do |l|
      s, p = l.split("\t", 2)
      [p.to_s, s.to_i]
    end
  end

  # За прошлые дни оставляем последний снимок дня, всего не больше KEEP
  def self.prune(path, fast, now)
    seen = {}
    list(path, fast).each_with_index do |s, i|
      day = s.time.strftime('%Y%m%d')
      extra = seen[day] && day != now.strftime('%Y%m%d')
      seen[day] = true
      File.delete(s.file) if extra || i >= KEEP
    end
  rescue SystemCallError
    nil
  end

  # Изменения по папкам, самые большие первыми. Папку пропускаем, если почти всё её изменение (от 80%)
  # пришлось на одну вложенную: показываем ту, где это случилось на самом деле.
  def self.diff(before, after, root_path, min: MIN_DELTA)
    delta = {}
    (before.keys | after.keys).each do |p|
      d = after[p].to_i - before[p].to_i
      delta[p] = d if d.abs >= min
    end
    biggest = Hash.new(0) # папка → самое большое изменение среди её вложенных
    delta.each do |p, d|
      par = parent(p) or next
      biggest[par] = d if d.abs > biggest[par].abs
    end
    delta.filter_map do |p, d|
      next if p == root_path || (biggest[p] * d).positive? && biggest[p].abs >= d.abs * 0.8

      Change.new(path: p, before: before[p], after: after[p], delta: d)
    end.sort_by { |c| -c.delta.abs }
  end

  def self.parent(path)
    i = path.rindex('\\') or return nil
    return nil if i == path.size - 1 # корень диска

    i == 2 ? path[0, 3] : path[0, i]
  end
end
