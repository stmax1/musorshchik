# frozen_string_literal: true
# Установленные программы (как «Установка и удаление программ»), их удаление
# и поиск остатков после удаления: папки и ветки реестра.
require 'rbconfig'
# Прямой путь к файлу, а не require 'win32/registry': в exe (Ocran) иначе RubyGems ищет спецификацию
# зависимого гема fiddle, которой нет в сборке, и программа молча падает при запуске.
require File.join(RbConfig::CONFIG['rubylibdir'], 'win32', 'registry.rb')
require 'fileutils'
require_relative 'win32'

module Programs
  App = Struct.new(:name, :publisher, :version, :size_kb, :date, :location, :uninstall,
                   :quiet_uninstall, :icon, :url, :msi, :reg_root, :reg_path, :reg_view, :key_name,
                   keyword_init: true) do
    def install_date_text
      return '' unless date.to_s =~ /\A(\d{4})(\d{2})(\d{2})\z/

      "#{Regexp.last_match(3)}.#{Regexp.last_match(2)}.#{Regexp.last_match(1)}"
    end

    def reg_full
      "#{reg_root == :hkcu ? 'HKCU' : 'HKLM'}\\#{reg_path}"
    end

    def bits
      reg_view == 32 ? '32' : '64'
    end
  end

  UNINSTALL = 'SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall'
  KEY_READ = Win32::Registry::KEY_READ
  WOW64_64 = 0x0100
  WOW64_32 = 0x0200

  SOURCES = [
    [:hklm, 64], [:hklm, 32], [:hkcu, 64]
  ].freeze

  def self.hive(root)
    root == :hkcu ? Win32::Registry::HKEY_CURRENT_USER : Win32::Registry::HKEY_LOCAL_MACHINE
  end

  def self.flag(view)
    view == 32 ? WOW64_32 : WOW64_64
  end

  def self.read(key, name)
    v = key[name]
    v.is_a?(String) ? v.strip : v
  rescue Win32::Registry::Error
    nil
  end

  # Список программ, без системных компонентов и обновлений Windows
  def self.list
    seen = {}
    apps = []
    SOURCES.each do |root, view|
      hive(root).open(UNINSTALL, KEY_READ | flag(view)) do |reg|
        reg.each_key do |sub, _|
          reg.open(sub, KEY_READ | flag(view)) do |k|
            name = read(k, 'DisplayName')
            next if name.nil? || name.empty?
            next if read(k, 'SystemComponent') == 1
            next if read(k, 'ParentKeyName') || %w[Update Hotfix Security\ Update].include?(read(k, 'ReleaseType'))

            un = read(k, 'UninstallString')
            next if un.nil? || un.empty?

            dedup = [name.downcase, read(k, 'DisplayVersion').to_s]
            next if seen[dedup]

            seen[dedup] = true
            apps << App.new(
              name: name, publisher: read(k, 'Publisher').to_s, version: read(k, 'DisplayVersion').to_s,
              size_kb: read(k, 'EstimatedSize'), date: read(k, 'InstallDate').to_s,
              location: read(k, 'InstallLocation').to_s.delete('"').chomp('\\'),
              uninstall: un, quiet_uninstall: read(k, 'QuietUninstallString'),
              icon: read(k, 'DisplayIcon').to_s, url: read(k, 'URLInfoAbout').to_s,
              msi: read(k, 'WindowsInstaller') == 1, reg_root: root, reg_view: view,
              reg_path: "#{UNINSTALL}\\#{sub}", key_name: sub
            )
          rescue Win32::Registry::Error
            next
          end
        end
      end
    rescue Win32::Registry::Error
      next
    end
    apps.sort_by { |a| a.name.downcase }
  end

  # Папка установки: InstallLocation, иначе папка из DisplayIcon / UninstallString
  def self.install_dir(app)
    cand = [app.location, exe_of(app.icon), exe_of(app.uninstall)].compact
    cand.each do |c|
      d = File.directory?(c) ? c : File.dirname(c)
      next if d.nil? || d.size < 4
      next if generic_dir?(d)

      return d if File.directory?(d)
    end
    nil
  end

  def self.exe_of(cmd)
    s = cmd.to_s.strip
    return nil if s.empty?

    s = s.split(',').first if s =~ /\.ico|,\s*-?\d+\z/i
    if s.start_with?('"')
      s[1..].split('"').first
    else
      s[/\A.*?\.exe/i] || s
    end
  end

  # Запуск родного деинсталлятора. MSI — через msiexec /x {код}.
  def self.uninstall!(app)
    cmd = app.uninstall.to_s
    if app.msi || cmd =~ /msiexec/i
      code = cmd[/\{[0-9A-F-]{36}\}/i] || app.key_name
      return Win32.shell_open('msiexec.exe', "/x #{code}")
    end
    exe = exe_of(cmd)
    params = cmd.sub(/\A\s*"?#{Regexp.escape(exe.to_s)}"?/i, '').strip
    Win32.shell_open(exe, params)
  end

  # ---------- поиск остатков ----------
  Leftover = Struct.new(:kind, :path, :size, :checked, :reason, keyword_init: true)

  STOP_WORDS = %w[the and for inc ltd llc corp corporation software systems technologies technology co gmbh
                  version edition x64 x86 64-bit 32-bit bit update setup installer program programs app application
                  microsoft windows tools tool driver drivers runtime redistributable package].freeze

  GENERIC_DIRS = [
    'program files', 'program files (x86)', 'programdata', 'common files', 'windows', 'system32', 'syswow64',
    'appdata', 'local', 'roaming', 'locallow', 'users', 'microsoft', 'temp', 'programs', 'startup',
    'start menu', 'desktop', 'documents', 'packages', 'microsoft shared', 'windowsapps', 'installer'
  ].freeze

  def self.generic_dir?(d)
    s = d.to_s
    return true if s =~ /\\(Package Cache|Installer|WinSxS|System32|SysWOW64)(\\|\z)/i

    GENERIC_DIRS.include?(File.basename(s).downcase) || s =~ /\A[A-Z]:\\?\z/i
  end

  # Значимые слова из названия программы / издателя
  def self.tokens(str)
    str.to_s.downcase.gsub(/\(.*?\)|\[.*?\]/, ' ').gsub(/v?\d+(\.\d+)+/, ' ')
       .split(/[^[:alnum:]+]+/).reject { |w| w.size < 3 || STOP_WORDS.include?(w) || w =~ /\A\d+\z/ }.uniq
  end

  def self.clean_name(app)
    n = app.name.gsub(/\(.*?\)|\[.*?\]/, ' ').gsub(/\s+v?\d+(\.\d+)+.*\z/i, '').gsub(/\s+(x64|x86|64-bit|32-bit)\b/i, '')
    n.strip.squeeze(' ')
  end

  def self.search_roots
    env = ->(k) { ENV[k].to_s }
    [
      env.('ProgramFiles'), env.('ProgramFiles(x86)'), env.('ProgramW6432'), env.('ProgramData'),
      env.('APPDATA'), env.('LOCALAPPDATA'), File.join(env.('LOCALAPPDATA'), 'Programs'),
      File.join(env.('USERPROFILE'), 'AppData', 'LocalLow'),
      File.join(env.('ProgramData'), 'Microsoft', 'Windows', 'Start Menu', 'Programs'),
      File.join(env.('APPDATA'), 'Microsoft', 'Windows', 'Start Menu', 'Programs'),
      File.join(env.('CommonProgramFiles')), File.join(env.('CommonProgramFiles(x86)'))
    ].map { |d| d.tr('/', '\\') }.select { |d| !d.empty? && File.directory?(d) }.uniq { |d| d.downcase }
  end

  # Насколько имя папки похоже на программу: :strong — точное совпадение названия/папки установки,
  # :weak — совпадает значимое слово. Возвращает nil, если не похоже.
  def self.match(dir_name, app, name_tokens, pub_tokens, exact_names)
    dn = dir_name.downcase
    return :strong if exact_names.include?(dn)

    words = dn.split(/[^[:alnum:]+]+/)
    return :weak if name_tokens.any? { |t| words.include?(t) || (t.size >= 5 && dn.include?(t)) }
    return :publisher if pub_tokens.any? { |t| words.include?(t) } && !pub_tokens.empty?

    nil
  end

  def self.dir_size(path)
    total = 0
    stack = [path]
    count = 0
    until stack.empty?
      d = stack.pop
      begin
        Dir.each_child(d) do |c|
          p = File.join(d, c)
          st = File.lstat(p)
          if st.directory? && !st.symlink?
            stack << p
          else
            total += st.size
          end
          count += 1
          return total if count > 200_000
        rescue SystemCallError
          next
        end
      rescue SystemCallError
        next
      end
    end
    total
  end

  # Понятное пояснение «что это за место» для остатка
  EXPLAIN = [
    [/\\WinGet\\Packages\\/i, 'программа, поставленная через winget (менеджер программ Windows)'],
    [/\\WinGet\\Links\\|\\WindowsApps\\[^\\]*\.exe\z/i, 'ярлык-команда для запуска из консоли'],
    [/\\Package Cache\\/i, 'кэш установщика: нужен для исправления/удаления программы'],
    [/\\Installer\\/i, 'данные установщика Windows'],
    [/\\Start Menu\\/i, 'ярлык в меню «Пуск»'],
    [/\\Desktop\\/i, 'ярлык/файл на рабочем столе'],
    [/\\AppData\\Roaming\\/i, 'настройки и данные программы (твой профиль)'],
    [/\\AppData\\Local\\Temp\\/i, 'временные файлы'],
    [/\\AppData\\Local\\Programs\\/i, 'папка программы, установленной только для тебя'],
    [/\\AppData\\Local\\/i, 'кэш и данные программы (твой профиль)'],
    [/\\ProgramData\\/i, 'общие данные программы для всех пользователей'],
    [/\\Program Files( \(x86\))?\\/i, 'папка установки программы'],
    [/\\Documents\\/i, 'в «Документах» — там могут быть ТВОИ файлы, проверь'],
    [/\A(HKCU|HKEY_CURRENT_USER)\\Software\\Classes\\/i, 'связь типов файлов / команд с программой'],
    [/\\Uninstall\\/i, 'запись в списке установленных программ'],
    [/\A(HKCU|HKEY_CURRENT_USER)\\/i, 'настройки программы в реестре (твои)'],
    [/\A(HKLM|HKEY_LOCAL_MACHINE)\\/i, 'настройки программы в реестре (общие)']
  ].freeze

  def self.explain(item)
    EXPLAIN.find { |re, _| item.path.match?(re) }&.last.to_s
  end

  def self.find_leftovers(app)
    out = []
    name_tokens = tokens(app.name)
    pub_tokens = tokens(app.publisher)
    exact = [app.name, clean_name(app), File.basename(app.location.to_s), File.basename(install_dir(app).to_s)]
            .map { |s| s.to_s.downcase.strip }.reject { |s| s.size < 3 || GENERIC_DIRS.include?(s) }.uniq
    seen = {}
    add = lambda do |kind, path, reason, checked|
      key = path.downcase
      next if seen[key]

      seen[key] = true
      size = kind == :dir ? dir_size(path) : (kind == :file ? File.size(path) : nil)
      out << Leftover.new(kind: kind, path: path, size: size, checked: checked, reason: reason)
    end

    # 1) папка установки
    inst = install_dir(app)
    add.call(:dir, inst, 'папка установки', true) if inst && File.directory?(inst)

    # 2) папки с похожими именами в стандартных местах (и на уровень ниже — папка издателя\программа)
    search_roots.each do |root|
      Dir.each_child(root) do |c|
        p = File.join(root, c).tr('/', '\\')
        next unless File.directory?(p)
        next if generic_dir?(p)

        m = match(c, app, name_tokens, pub_tokens, exact)
        if m == :strong || m == :weak
          add.call(:dir, p, m == :strong ? 'точное совпадение имени' : 'похожее имя', m == :strong)
        elsif m == :publisher
          # папка издателя: смотрим внутрь
          begin
            Dir.each_child(p) do |cc|
              pp = File.join(p, cc).tr('/', '\\')
              next unless File.directory?(pp)

              m2 = match(cc, app, name_tokens, [], exact)
              add.call(:dir, pp, "в папке издателя #{c}", m2 == :strong) if m2
            end
          rescue SystemCallError
            nil
          end
        end
      rescue SystemCallError
        next
      end
    rescue SystemCallError
      next
    end

    # 3) ярлыки на рабочих столах
    [File.join(ENV['USERPROFILE'].to_s, 'Desktop'), File.join(ENV['PUBLIC'].to_s, 'Desktop')].each do |d|
      next unless File.directory?(d)

      Dir.glob(File.join(d.tr('\\', '/'), '*.lnk')).each do |f|
        base = File.basename(f, '.lnk')
        m = match(base, app, name_tokens, [], exact)
        add.call(:file, f.tr('/', '\\'), 'ярлык на рабочем столе', m == :strong) if m == :strong || m == :weak
      end
    end

    # 4) реестр
    reg_candidates(app, exact, name_tokens, pub_tokens).each do |root, view, path, reason, strong|
      add.call(:reg, "#{root == :hkcu ? 'HKCU' : 'HKLM'}#{view == 32 ? '(32)' : ''}\\#{path}", reason, strong)
    end
    out
  end

  def self.searchable_name?(name)
    name.to_s.strip.size >= 3 && !tokens(name).empty?
  end

  # Остатки программы, которой уже нет в списке. Всё, что похоже на установленные программы, не показываем.
  # Возвращает [App, остатки, названия установленных программ, из-за которых что-то скрыто]
  def self.find_by_name(name, installed = list)
    app = App.new(name: name.strip, publisher: '', location: '', reg_view: 64)
    known = installed.map do |a|
      [a.name, install_dir(a)&.downcase&.chomp('\\'), [clean_name(a).downcase, a.name.downcase], tokens("#{a.name} #{a.publisher}")]
    end
    hidden = []
    items = find_leftovers(app).reject do |l|
      path = l.path.downcase
      words = tokens(File.basename(l.path.tr('\\', '/')))
      owner = known.find do |_n, dir, names, toks|
        (dir && (dir == path || dir.start_with?("#{path}\\") || path.start_with?("#{dir}\\"))) ||
          names.include?(File.basename(path.tr('\\', '/')).sub(/\.lnk\z/, '')) || (!words.empty? && (words - toks).empty?)
      end
      hidden << owner[0] if owner
      owner
    end
    items.each { |l| l.checked = false }
    [app, items, hidden.uniq]
  end

  def self.key_exists?(root, view, path)
    hive(root).open(path, KEY_READ | flag(view)) { true }
  rescue Win32::Registry::Error
    false
  end

  def self.subkeys(root, view, path)
    list = []
    hive(root).open(path, KEY_READ | flag(view)) { |k| k.each_key { |s, _| list << s } }
    list
  rescue Win32::Registry::Error
    []
  end

  def self.reg_candidates(app, exact, name_tokens, pub_tokens)
    res = []
    # сама запись деинсталлятора (если после удаления осталась)
    res << [app.reg_root, app.reg_view, app.reg_path, 'запись в списке программ', true] if app.reg_path && key_exists?(app.reg_root, app.reg_view, app.reg_path)
    [[:hkcu, 64], [:hklm, 64], [:hklm, 32]].each do |root, view|
      next if root == :hkcu && view == 32

      subkeys(root, view, 'SOFTWARE').each do |s|
        sl = s.downcase
        next if GENERIC_DIRS.include?(sl) || %w[classes policies wow6432node clients registeredapplications].include?(sl)

        m = match(s, app, name_tokens, pub_tokens, exact)
        if m == :strong || m == :weak
          res << [root, view, "SOFTWARE\\#{s}", m == :strong ? 'ветка с именем программы' : 'ветка с похожим именем', m == :strong]
        elsif m == :publisher
          subkeys(root, view, "SOFTWARE\\#{s}").each do |ss|
            m2 = match(ss, app, name_tokens, [], exact)
            res << [root, view, "SOFTWARE\\#{s}\\#{ss}", "в ветке издателя #{s}", m2 == :strong] if m2
          end
        end
      end
    end
    res
  end

  PROTECTED = [
    /\A[A-Z]:\\?\z/i, /\A[A-Z]:\\Windows(\\|\z)/i, /\A[A-Z]:\\Users(\\[^\\]+)?\z/i,
    /\A[A-Z]:\\Users\\[^\\]+\\(AppData|Desktop|Documents|Downloads)(\\(Local|Roaming|LocalLow))?\z/i
  ].freeze

  # Нельзя удалять: корни, Windows, профили, стандартные папки и места поиска целиком
  def self.protected_path?(path)
    p = path.to_s.chomp('\\')
    PROTECTED.any? { |re| p.match?(re) } || generic_dir?(p) ||
      search_roots.any? { |r| r.casecmp?(p) }
  end

  # Удаление отмеченных остатков: файлы/папки — в Корзину, реестр — сначала .reg-копия, потом удаление.
  def self.remove_leftovers(items, backup_dir)
    FileUtils.mkdir_p(backup_dir)
    done = []
    failed = []
    items.each do |it|
      ok = case it.kind
           when :dir, :file
             !protected_path?(it.path) && Win32.recycle(it.path) && !File.exist?(it.path)
           when :reg
             reg_delete(it.path, backup_dir)
           end
      (ok ? done : failed) << it
    end
    [done, failed]
  end

  # Задание для копии программы, запущенной с правами администратора: файл Marshal [[kind, path], ...], backup_dir
  def self.run_cleanup_job(file)
    list, backup = Marshal.load(File.binread(file))
    items = list.map { |k, p| Leftover.new(kind: k, path: p, checked: true) }
    done, = remove_leftovers(items, backup)
    File.binwrite("#{file}.out", Marshal.dump(done.map(&:path)))
  rescue StandardError => e
    File.write("#{file}.err", e.full_message(highlight: false))
  end

  # Запустить себя же с правами администратора (UAC) и удалить эти остатки. Возвращает удалённые пути или nil.
  def self.cleanup_elevated(items, backup_dir)
    file = File.join(ENV['TEMP'] || Dir.tmpdir, "musor-job-#{Process.pid}-#{rand(1 << 30)}.bin").tr('/', '\\')
    File.binwrite(file, Marshal.dump([items.map { |l| [l.kind, l.path] }, backup_dir]))
    exe = Win32.self_exe
    code = if exe
             Win32.run_hidden(exe, %(--cleanup "#{file}"), 600_000, verb: 'runas')
           else
             rubyw = File.join(RbConfig::CONFIG['bindir'], 'rubyw.exe')
             script = File.expand_path('../scanner.rb', __dir__)
             Win32.run_hidden(rubyw, %("#{script}" --cleanup "#{file}"), 600_000, verb: 'runas')
           end
    return nil if code.nil? # отказались в окне UAC

    out = "#{file}.out"
    File.exist?(out) ? Marshal.load(File.binread(out)) : []
  ensure
    [file, "#{file}.out", "#{file}.err"].each { |f| File.delete(f) if f && File.exist?(f) }
  end

  def self.reg_delete(spec, backup_dir)
    m = spec.match(/\A(HKCU|HKLM)(\(32\))?\\(SOFTWARE\\.+)\z/i)
    return false unless m

    full = "#{m[1]}\\#{m[3]}"
    view = m[2] ? '/reg:32' : '/reg:64'
    file = File.join(backup_dir, "#{Time.now.strftime('%Y%m%d-%H%M%S')}-#{m[3].gsub(/[\\\/:*?"<>|]/, '_')[0, 80]}.reg")
    # reg.exe запускаем без консольного окна; путь в кавычках (в именах веток бывают пробелы)
    return false unless Win32.run_hidden('reg.exe', %(export "#{full}" "#{file.tr('/', '\\')}" /y #{view})) == 0

    Win32.run_hidden('reg.exe', %(delete "#{full}" /f #{view})) == 0
  end
end
