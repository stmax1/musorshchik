# frozen_string_literal: true
# Очистка: временные файлы, кэш браузеров, загруженные обновления, отчёты об ошибках, корзина.
# Удаляет НАВСЕГДА, но только внутри перечисленных служебных папок. Ссылки (junction/symlink) не открываем
# и не удаляем то, на что они указывают. Занятые файлы пропускаем.
require 'fiddle/import'
require_relative 'win32'

module Win32
  module K32Attr
    extend Fiddle::Importer
    dlload 'kernel32.dll'
    extern 'unsigned int GetFileAttributesW(void*)'
  end

  module Shell32Bin
    extend Fiddle::Importer
    dlload 'shell32.dll'
    extern 'long SHQueryRecycleBinW(void*, void*)'
    extern 'long SHEmptyRecycleBinW(void*, void*, unsigned int)'
  end

  REPARSE = 0x400

  def self.reparse?(path)
    a = K32Attr.GetFileAttributesW(w(path.tr('/', '\\')))
    a != 0xFFFFFFFF && a.anybits?(REPARSE)
  end

  # [байт, штук] во всех корзинах
  def self.recycle_bin_info
    q = Fiddle::Pointer.malloc(24, Fiddle::RUBY_FREE)
    q[0, 24] = [24, 0, 0].pack('Q<3')
    return [0, 0] unless Shell32Bin.SHQueryRecycleBinW(nil, q).zero?

    _sz, bytes, items = q[0, 24].unpack('Q<3')
    [bytes, items]
  end

  def self.empty_recycle_bin
    # без подтверждения (уже спросили), без прогресса и звука
    Shell32Bin.SHEmptyRecycleBinW(nil, nil, 0x1 | 0x2 | 0x4).zero?
  end
end

module Cleaner
  DAY = 24 * 3600

  Category = Struct.new(:id, :name, :hint, :default, :admin, :roots, :min_age, :only_glob,
                        :bytes, :files, :checked, keyword_init: true)

  def self.env(k) = ENV[k].to_s.tr('/', '\\')

  def self.browser_cache_dirs
    la = env('LOCALAPPDATA')
    ra = env('APPDATA')
    chromium = {
      'Chrome' => "#{la}\\Google\\Chrome\\User Data", 'Edge' => "#{la}\\Microsoft\\Edge\\User Data",
      'Яндекс' => "#{la}\\Yandex\\YandexBrowser\\User Data", 'Brave' => "#{la}\\BraveSoftware\\Brave-Browser\\User Data",
      'Vivaldi' => "#{la}\\Vivaldi\\User Data", 'Opera' => "#{ra}\\Opera Software\\Opera Stable",
      'Opera GX' => "#{ra}\\Opera Software\\Opera GX Stable"
    }
    dirs = []
    chromium.each_value do |ud|
      next unless File.directory?(ud)

      profiles = Dir.glob("#{ud.tr('\\', '/')}/{Default,Profile *,Guest Profile}") + [ud.tr('\\', '/')]
      profiles.each do |p|
        %w[Cache Code\ Cache GPUCache Service\ Worker/CacheStorage].each do |c|
          d = File.join(p, c)
          dirs << d.tr('/', '\\') if File.directory?(d)
        end
      end
    end
    Dir.glob("#{la.tr('\\', '/')}/Mozilla/Firefox/Profiles/*/cache2").each { |d| dirs << d.tr('/', '\\') }
    dirs.uniq
  end

  def self.categories
    win = env('SystemRoot').then { |s| s.empty? ? 'C:\\Windows' : s }
    pd = env('ProgramData')
    la = env('LOCALAPPDATA')
    [
      Category.new(id: :user_temp, name: 'Временные файлы (мои)', default: true, roots: [env('TEMP')], min_age: DAY,
                   hint: 'Папка TEMP: остатки установок и программ. Только старше суток.'),
      Category.new(id: :win_temp, name: 'Временные файлы Windows', default: true, admin: true, roots: ["#{win}\\Temp"],
                   min_age: DAY, hint: 'C:\\Windows\\Temp. Только старше суток.'),
      Category.new(id: :browsers, name: 'Кэш браузеров', default: true, roots: browser_cache_dirs, min_age: 0,
                   hint: 'Только кэш страниц. Пароли, вкладки, история, куки не трогаются. У открытого браузера часть файлов занята.'),
      Category.new(id: :wu, name: 'Загруженные обновления Windows', default: true, admin: true,
                   roots: ["#{win}\\SoftwareDistribution\\Download"], min_age: DAY,
                   hint: 'Установочные файлы уже установленных обновлений.'),
      Category.new(id: :delivery, name: 'Кэш «Оптимизации доставки»', default: true, admin: true,
                   roots: ["#{win}\\ServiceProfiles\\NetworkService\\AppData\\Local\\Microsoft\\Windows\\DeliveryOptimization\\Cache",
                           "#{win}\\SoftwareDistribution\\DeliveryOptimization"], min_age: 0,
                   hint: 'Куски обновлений для раздачи другим компьютерам.'),
      Category.new(id: :wer, name: 'Отчёты об ошибках и дампы программ', default: true, admin: true,
                   roots: ["#{pd}\\Microsoft\\Windows\\WER\\ReportArchive", "#{pd}\\Microsoft\\Windows\\WER\\ReportQueue",
                           "#{la}\\CrashDumps", "#{la}\\Microsoft\\Windows\\WER\\ReportArchive"], min_age: 0,
                   hint: 'Отчёты для Microsoft о падениях программ.'),
      Category.new(id: :thumbs, name: 'Кэш эскизов Проводника', default: false,
                   roots: ["#{la}\\Microsoft\\Windows\\Explorer"], only_glob: 'thumbcache_*.db', min_age: 0,
                   hint: 'Пересоздаётся сам. Пока Проводник открыт, часть занята.'),
      Category.new(id: :bsod, name: 'Дампы синих экранов', default: false, admin: true,
                   roots: ["#{win}\\Minidump", "#{win}\\MEMORY.DMP"], min_age: 0,
                   hint: 'Нужны для разбора причин BSOD — удаляйте, только если не нужны.'),
      Category.new(id: :recycle, name: 'Корзина', default: false, roots: [], min_age: 0,
                   hint: 'Очищается полностью и навсегда.')
    ].each { |c| c.roots = c.roots.reject { |r| r.to_s.empty? || r =~ /\A\\/ } }
  end

  # Обход файлов категории без захода в ссылки: yield(path, size, mtime)
  def self.each_file(cat)
    cat.roots.each do |root|
      if File.file?(root)
        st = File.lstat(root)
        yield root, st.size, st.mtime
        next
      end
      next unless File.directory?(root) && !Win32.reparse?(root)

      stack = [root]
      until stack.empty?
        d = stack.pop
        begin
          Dir.each_child(d) do |name|
            p = "#{d}\\#{name}"
            begin
              st = File.lstat(p)
              if st.directory?
                stack << p unless st.symlink? || Win32.reparse?(p)
              elsif !st.symlink?
                next if cat.only_glob && !File.fnmatch(cat.only_glob, name, File::FNM_CASEFOLD)

                yield p, st.size, st.mtime
              end
            rescue SystemCallError
              next
            end
          end
        rescue SystemCallError
          next
        end
      end
    end
  end

  def self.analyze(cat)
    if cat.id == :recycle
      cat.bytes, cat.files = Win32.recycle_bin_info
      return cat
    end
    limit = Time.now - cat.min_age.to_i
    bytes = files = 0
    each_file(cat) do |_p, size, mtime|
      next if mtime > limit

      bytes += size
      files += 1
    end
    cat.bytes = bytes
    cat.files = files
    cat
  end

  # Удаляет файлы категории (старше min_age), затем пустые папки внутри корней (сами корни остаются).
  # Возвращает [удалено байт, удалено файлов, пропущено файлов]
  def self.clean(cat)
    if cat.id == :recycle
      bytes, items = Win32.recycle_bin_info
      return Win32.empty_recycle_bin ? [bytes, items, 0] : [0, 0, items]
    end
    limit = Time.now - cat.min_age.to_i
    freed = removed = skipped = 0
    each_file(cat) do |p, size, mtime|
      next if mtime > limit

      begin
        File.delete(p)
        freed += size
        removed += 1
      rescue SystemCallError
        begin
          File.chmod(0o666, p) # снять «только чтение» и попробовать ещё раз
          File.delete(p)
          freed += size
          removed += 1
        rescue SystemCallError
          skipped += 1
        end
      end
    end
    # пустые подпапки — снизу вверх, только не ссылки и не сами корни
    cat.roots.each do |root|
      next unless File.directory?(root) && !Win32.reparse?(root) && !cat.only_glob

      collect = [root]
      all = []
      until collect.empty?
        d = collect.pop
        begin
          Dir.each_child(d) do |n|
            p = "#{d}\\#{n}"
            st = File.lstat(p)
            next unless st.directory? && !st.symlink? && !Win32.reparse?(p)

            all << p
            collect << p
          rescue SystemCallError
            next
          end
        rescue SystemCallError
          next
        end
      end
      all.sort_by { |p| -p.size }.each do |p|
        Dir.rmdir(p) if Dir.empty?(p) && File.mtime(p) <= limit # свежие пустые папки не трогаем
      rescue SystemCallError
        next
      end
    end
    [freed, removed, skipped]
  end
end
