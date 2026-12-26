# frozen_string_literal: true
# Обновление с GitHub: version.txt последнего выпуска → установщик → проверка SHA-256 → тихая установка.
require 'digest/sha2' # не просто digest: иначе сборка не увидит sha2 и не положит его в программу
require 'fiddle/import'
require 'fileutils'
require 'tmpdir'
require_relative 'win32'
require_relative 'version'

module Updater
  # Скачивание через Windows: сами берутся системный прокси и сертификаты
  module Urlmon
    extend Fiddle::Importer
    dlload 'urlmon.dll'
    extern 'long URLDownloadToFileW(void*, void*, void*, unsigned int, void*)'
  end

  Release = Struct.new(:version, :sha256, keyword_init: true)
  SETUP = 'Musorshchik-Setup.exe'

  def self.download(url, file)
    raise 'адрес не из нашего репозитория' unless url.start_with?("#{Musor::REPO}/")

    rc = Urlmon.URLDownloadToFileW(nil, Win32.w(url), Win32.w(file.tr('/', '\\')), 0, nil)
    raise "не удалось скачать (код #{format('0x%08X', rc & 0xFFFFFFFF)}), проверьте интернет" unless rc.zero? && File.exist?(file)
  end

  def self.parse(text)
    ver = text[/^version=(\d+\.\d+\.\d+)\s*$/, 1]
    sha = text[/^sha256=(\h{64})\s*$/, 1]
    raise 'непонятный ответ о последней версии' unless ver && sha

    Release.new(version: ver, sha256: sha.downcase)
  end

  def self.latest
    Dir.mktmpdir('musor-upd-') do |d|
      f = File.join(d, 'version.txt')
      # ?t= — чтобы Windows не отдала старый ответ из кэша
      download("#{Musor::REPO}/releases/latest/download/version.txt?t=#{Time.now.to_i}", f)
      parse(File.read(f, encoding: 'UTF-8'))
    end
  end

  def self.newer?(version, than = Musor::VERSION)
    (version.split('.').map(&:to_i) <=> than.split('.').map(&:to_i)) == 1
  end

  # Папка установленной программы или nil (запуск из исходников)
  def self.install_dir
    exe = Win32.self_exe or return nil
    d = File.dirname(exe.tr('\\', '/'))
    File.exist?(File.join(d, 'Uninstall.exe')) ? d.tr('/', '\\') : nil
  end

  # Скачать и проверить установщик; возвращает путь
  def self.fetch(rel)
    f = File.join(Dir.mktmpdir('musor-upd-'), SETUP)
    download("#{Musor::REPO}/releases/download/v#{rel.version}/#{SETUP}", f)
    return f.tr('/', '\\') if verify(f, rel.sha256)

    FileUtils.rm_rf(File.dirname(f))
    raise 'файл обновления повреждён (не сошлась контрольная сумма), ничего не установлено'
  end

  def self.verify(file, sha) = Digest::SHA256.file(file).hexdigest == sha

  # Запустить установщик; он дождётся закрытия программы, поставит новую версию и откроет её.
  # /D — последним и без кавычек, так требует NSIS.
  def self.install(setup, dir) = Win32.shell_open(setup, "/S /RESTART /D=#{dir}")

  # ---- тихая проверка раз в сутки ----
  def self.stamp = File.join(ENV['APPDATA'].to_s, 'Musorshchik', 'update-check')

  def self.due?(now = Time.now)
    return false if ENV['MUSOR_NO_UPDATE_CHECK'] || install_dir.nil?

    !File.exist?(stamp) || now - File.mtime(stamp) > 86_400
  end

  def self.checked!
    FileUtils.mkdir_p(File.dirname(stamp))
    File.write(stamp, Time.now.to_s)
  rescue SystemCallError
    nil
  end
end
