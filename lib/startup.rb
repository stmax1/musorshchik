# frozen_string_literal: true
# Автозагрузка: реестр Run, папки «Автозагрузка», задачи планировщика при входе/запуске.
# Включение/отключение — как в Диспетчере задач (ветки StartupApproved), задачи — флаг Enabled.
require 'rbconfig'
require File.join(RbConfig::CONFIG['rubylibdir'], 'win32', 'registry.rb') # см. programs.rb
require 'win32ole'
require 'fileutils'
require_relative 'win32'

module Startup
  Item = Struct.new(:kind, :name, :command, :target, :where, :enabled, :root, :view, :key, :file, :task_path,
                    keyword_init: true) do
    def missing?
      t = target.to_s
      return false if t.empty? || t !~ /\A[A-Za-z]:\\/

      !File.exist?(t)
    end

    # Скачивание и запуск кода из интернета, закодированные команды — так закрепляются трояны
    SUSPICIOUS = %r{\biex\b|invoke-expression|\birm\b|invoke-restmethod|downloadstring|downloadfile|invoke-webrequest|
                    frombase64string|\s-e(nc|ncodedcommand)?\s+[A-Za-z0-9+/=]{20,}|mshta\s+["']?https?:|
                    https?://\d+\.\d+\.\d+\.\d+|bitsadmin.*/transfer|certutil.*urlcache}xi

    def suspicious? = command.to_s.match?(SUSPICIOUS)

    def note
      return '⚠ ПОДОЗРИТЕЛЬНО: качает и запускает код из интернета' if suspicious?
      return 'файл не найден — битая запись' if missing?

      ''
    end

    def where_text
      { run_cu: 'Реестр: только я', run_lm: 'Реестр: все пользователи', run_lm32: 'Реестр: все (32 бит)',
        folder_cu: 'Папка «Автозагрузка»', folder_all: 'Папка «Автозагрузка» (общая)', task: 'Планировщик' }[kind]
    end
  end

  RUN = 'SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Run'
  APPROVED = 'SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Explorer\\StartupApproved'
  KEY_READ = Win32::Registry::KEY_READ
  KEY_ALL = Win32::Registry::KEY_ALL_ACCESS
  WOW64_64 = 0x0100
  WOW64_32 = 0x0200

  def self.hive(root)
    root == :hkcu ? Win32::Registry::HKEY_CURRENT_USER : Win32::Registry::HKEY_LOCAL_MACHINE
  end

  def self.user_folder = File.join(ENV['APPDATA'].to_s, 'Microsoft', 'Windows', 'Start Menu', 'Programs', 'Startup').tr('/', '\\')
  def self.common_folder = File.join(ENV['ProgramData'].to_s, 'Microsoft', 'Windows', 'Start Menu', 'Programs', 'StartUp').tr('/', '\\')

  # Состояние из StartupApproved: true — включено (нет записи тоже значит «включено»)
  def self.approved?(root, sub, name)
    data = nil
    hive(root).open("#{APPROVED}\\#{sub}", KEY_READ | WOW64_64) { |k| data = k.read_bin(name) }
    data.nil? || data.getbyte(0).nobits?(1) # 2/6 — вкл, 3/7 — выкл
  rescue Win32::Registry::Error
    true
  end

  def self.set_approved(root, sub, name, on)
    bytes = if on
              [2, 0, 0].pack('VVV')
            else
              ft = ((Time.now.to_r + 11_644_473_600) * 10_000_000).to_i
              [3, ft & 0xFFFFFFFF, ft >> 32].pack('VVV')
            end
    hive(root).create("#{APPROVED}\\#{sub}", KEY_ALL | WOW64_64) { |k| k.write(name, Win32::Registry::REG_BINARY, bytes) }
    true
  end

  def self.list(include_microsoft: false)
    items = []
    [[:run_cu, :hkcu, 64, 'Run'], [:run_lm, :hklm, 64, 'Run'], [:run_lm32, :hklm, 32, 'Run32']].each do |kind, root, view, sub|
      hive(root).open(RUN, KEY_READ | (view == 32 ? WOW64_32 : WOW64_64)) do |k|
        k.each_value do |name, _type, val|
          cmd = val.to_s
          items << Item.new(kind: kind, name: name, command: cmd, target: expand(exe_of(cmd)), root: root, view: view,
                            key: sub, enabled: approved?(root, sub, name))
        end
      end
    rescue Win32::Registry::Error
      next
    end
    [[:folder_cu, user_folder, :hkcu], [:folder_all, common_folder, :hklm]].each do |kind, dir, root|
      next unless File.directory?(dir)

      Dir.children(dir).each do |f|
        next if f.casecmp?('desktop.ini')

        path = File.join(dir, f)
        target = f =~ /\.lnk\z/i ? lnk_target(path) : path
        items << Item.new(kind: kind, name: File.basename(f, '.*'), command: target, target: target, file: path,
                          root: root, key: 'StartupFolder', enabled: approved?(root, 'StartupFolder', f))
      end
    end
    items.concat(tasks(include_microsoft))
    items
  end

  def self.expand(s)
    s.to_s.gsub(/%([^%]+)%/) { ENV[Regexp.last_match(1)] || Regexp.last_match(0) }
  end

  def self.exe_of(cmd)
    s = cmd.to_s.strip
    return '' if s.empty?

    if s.start_with?('"')
      s[1..].split('"').first.to_s
    else
      s[/\A.*?\.(exe|bat|cmd|com|vbs|js|ps1|lnk)\b/i] || s.split(' ').first.to_s
    end
  end

  def self.shell
    @shell ||= WIN32OLE.new('WScript.Shell')
  end

  def self.lnk_target(path)
    sc = shell.CreateShortcut(path)
    t = sc.TargetPath.to_s
    t.empty? ? path : t
  rescue StandardError
    path
  end

  # Задачи планировщика с триггером «при входе» (9) или «при запуске» (8)
  def self.tasks(include_microsoft)
    svc = WIN32OLE.new('Schedule.Service')
    svc.Connect
    out = []
    walk = lambda do |folder|
      return if !include_microsoft && folder.Path =~ /\A\\Microsoft(\\|\z)/i

      folder.GetTasks(1).each do |t| # 1 = включая скрытые
        d = t.Definition
        trig = d.Triggers.each.map(&:Type)
        next unless trig.any? { |x| [8, 9].include?(x) }

        act = d.Actions.each.find { |a| a.Type.zero? } # 0 = запуск программы
        next unless act

        exe = expand(act.Path.to_s.delete('"'))
        out << Item.new(kind: :task, name: t.Name, command: "#{exe} #{act.Arguments}".strip, target: exe,
                        task_path: t.Path, enabled: t.Enabled)
      rescue StandardError
        next
      end
      folder.GetFolders(0).each { |f| walk.call(f) }
    end
    walk.call(svc.GetFolder('\\'))
    out
  rescue StandardError
    []
  end

  def self.set_enabled(item, on)
    case item.kind
    when :task
      svc = WIN32OLE.new('Schedule.Service')
      svc.Connect
      svc.GetFolder('\\').GetTask(item.task_path).Enabled = on
    when :folder_cu, :folder_all
      set_approved(item.root, 'StartupFolder', File.basename(item.file), on)
    else
      set_approved(item.root, item.key, item.name, on)
    end
    item.enabled = on
    true
  rescue StandardError => e
    raise "#{e.message.lines.first&.strip} (для общих записей и задач нужны права администратора)"
  end

  # Удалить из автозагрузки: значение реестра (сначала копия .reg всей ветки Run), ярлык — в Корзину.
  # Задачи — с копией XML.
  def self.remove(item, backup_dir)
    case item.kind
    when :task
      # сначала копия XML (вернуть: Планировщик → Импорт задачи), потом удаление
      FileUtils.mkdir_p(backup_dir)
      svc = WIN32OLE.new('Schedule.Service')
      svc.Connect
      task = svc.GetFolder('\\').GetTask(item.task_path)
      file = File.join(backup_dir, "#{Time.now.strftime('%Y%m%d-%H%M%S')}-Задача-#{item.name.gsub(/[\\\/:*?"<>|]/, '_')[0, 60]}.xml")
      File.binwrite(file, "\uFEFF#{task.Xml}".encode('UTF-16LE')) # Планировщик импортирует UTF-16 с BOM
      parent, name = item.task_path.match(/\A(.*)\\([^\\]+)\z/).captures
      svc.GetFolder(parent.empty? ? '\\' : parent).DeleteTask(name, 0)
      true    when :folder_cu, :folder_all
      Win32.recycle(item.file) && !File.exist?(item.file)
    else
      FileUtils.mkdir_p(backup_dir)
      full = "#{item.root == :hkcu ? 'HKCU' : 'HKLM'}\\#{RUN}"
      view = item.view == 32 ? '/reg:32' : '/reg:64'
      file = File.join(backup_dir, "#{Time.now.strftime('%Y%m%d-%H%M%S')}-Run-#{item.name.gsub(/[\\\/:*?"<>|]/, '_')[0, 60]}.reg")
      raise 'не удалось сохранить копию .reg' unless Win32.run_hidden('reg.exe', %(export "#{full}" "#{file.tr('/', '\\')}" /y #{view})) == 0

      hive(item.root).open(RUN, KEY_ALL | (item.view == 32 ? WOW64_32 : WOW64_64)) { |k| k.delete_value(item.name) }
      true
    end
  rescue Win32::Registry::Error => e
    raise "#{e.message} (нужны права администратора?)"
  end
end
