# frozen_string_literal: true
# Личные файлы в дереве сканирования: без системных папок, установленных программ и служебных данных.
# Общая основа вкладок «Что удалить» и «Дубликаты».
require 'fiddle/import'
require_relative 'fs_tree'
require_relative 'programs'

module Win32
  module K32File
    extend Fiddle::Importer
    dlload 'kernel32.dll'
    extern 'unsigned int GetFileAttributesW(void*)'
  end

  # Файл только в облаке (OneDrive, iCloud): места на диске не занимает, а чтение начнёт его скачивать
  CLOUD_ATTRS = 0x1000 | 0x40000 | 0x400000 # OFFLINE | RECALL_ON_OPEN | RECALL_ON_DATA_ACCESS

  SYSTEM_ATTR = 0x4

  # Файл, который нельзя трогать: только в облаке или системный
  def self.off_limits?(path)
    a = K32File.GetFileAttributesW(w("\\\\?\\#{path}"))
    a != 0xFFFFFFFF && a.anybits?(CLOUD_ATTRS | SYSTEM_ATTR)
  end
end

module UserFiles
  Item = Struct.new(:node, :path, :size, :mtime, :reason, :group, keyword_init: true)

  # Никогда не предлагаем
  SYSTEM = /\A[A-Z]:\\(Windows|Windows\.old|Program Files|Program Files \(x86\)|ProgramData|Config\.Msi|Recovery|Boot|EFI|PerfLogs|MSOCache|System Volume Information|\$[^\\]*|(pagefile|hiberfil|swapfile)\.sys)(\\|\z)/i
  DOWNLOADS = /\\(Downloads|Загрузки)\\/i
  # Служебное: пропускаем, если пользователь сам не выбрал папку внутри. Папки с точки (.cache, .git) заводят программы
  SERVICE = /\\(AppData|\.[^\\]+|node_modules|steamapps|WindowsApps)(\\|\z)/i

  def self.install_dirs
    Programs.list.filter_map { |a| Programs.install_dir(a)&.downcase&.chomp('\\') }.uniq
  rescue StandardError
    []
  end

  def self.skip_dir?(path, root_path, installed)
    return true if path.match?(SYSTEM)
    return true if path.match?(SERVICE) && !root_path.match?(SERVICE)

    installed.include?(path.downcase)
  end

  # Обход: yield(node, path) по файлам, которые хранятся в дереве поштучно (от 512 КБ)
  def self.each(root, installed: install_dirs)
    root_path = root.path
    return if root_path.match?(SYSTEM)

    stack = [[root, root_path]]
    until stack.empty?
      dir, path = stack.pop
      base = path.end_with?('\\') ? path : "#{path}\\"
      dir.children.each do |c|
        next if c.virtual

        p = base + c.name
        if c.dir?
          stack << [c, p] unless skip_dir?(p, root_path, installed)
        elsif !p.match?(SYSTEM) # $MFT, файл подкачки
          yield c, p
        end
      end
    end
  end

  # Сведения с диска; nil — файла уже нет, он изменился после сканирования, системный или лежит только в облаке
  def self.item(node, path)
    st = File.lstat(path)
    return nil if !st.file? || st.size != node.size || Win32.off_limits?(path)

    Item.new(node: node, path: path, size: st.size, mtime: st.mtime)
  rescue SystemCallError
    nil
  end

  # Файл тот же, что был при поиске?
  def self.same?(item)
    st = File.lstat(item.path)
    st.file? && st.size == item.size && st.mtime == item.mtime
  rescue SystemCallError
    false
  end
end
