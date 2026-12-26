# frozen_string_literal: true
# Кто держит файлы/папки: процессы, запущенные из них (путь exe), и процессы с открытыми файлами
# (Windows Restart Manager — тот же механизм, что у установщиков «закройте программы»).
# Принудительное завершение — только после подтверждения пользователя; себя, своих предков и программы из keep.txt не трогаем.
require 'fiddle/import'
require 'win32ole'
require_relative 'win32'

module Lockers
  module Rm
    extend Fiddle::Importer
    dlload 'rstrtmgr.dll'
    extern 'unsigned long RmStartSession(void*, unsigned long, void*)'
    extern 'unsigned long RmRegisterResources(unsigned long, unsigned int, void*, unsigned int, void*, unsigned int, void*)'
    extern 'unsigned long RmGetList(unsigned long, void*, void*, void*, void*)'
    extern 'unsigned long RmEndSession(unsigned long)'
  end

  Proc_ = Struct.new(:pid, :name, :exe, :cmd, :parent, :guard, keyword_init: true)

  INFO_SIZE = 668 # RM_PROCESS_INFO
  MAX_FILES = 3000
  # системные — не завершать никогда
  SYSTEM = %w[system smss.exe csrss.exe wininit.exe winlogon.exe services.exe lsass.exe svchost.exe
              dwm.exe fontdrvhost.exe registry memory\ compression].freeze

  def self.wmi
    @wmi ||= WIN32OLE.connect('winmgmts:\\\\.\\root\\cimv2')
  end

  def self.processes
    list = {}
    wmi.ExecQuery('SELECT ProcessId, ParentProcessId, Name, ExecutablePath, CommandLine FROM Win32_Process').each do |p|
      list[p.ProcessId.to_i] = Proc_.new(pid: p.ProcessId.to_i, parent: p.ParentProcessId.to_i, name: p.Name.to_s,
                                          exe: p.ExecutablePath.to_s, cmd: p.CommandLine.to_s)
    end
    list
  end

  def self.files_under(paths)
    files = []
    paths.each do |p|
      p = p.tr('/', '\\')
      if File.file?(p)
        files << p
      elsif File.directory?(p)
        stack = [p]
        until stack.empty? || files.size >= MAX_FILES
          d = stack.pop
          begin
            Dir.each_child(d) do |n|
              f = "#{d}\\#{n}"
              File.directory?(f) && !File.symlink?(f) ? stack << f : files << f
            end
          rescue SystemCallError
            next
          end
        end
      end
    end
    files.first(MAX_FILES)
  end

  def self.rm_pids(files)
    return [] if files.empty?

    h = Fiddle::Pointer.malloc(4, Fiddle::RUBY_FREE)
    key = Fiddle::Pointer.malloc(66, Fiddle::RUBY_FREE)
    return [] unless Rm.RmStartSession(h, 0, key).zero?

    sess = h[0, 4].unpack1('L<')
    begin
      bufs = files.map { |f| s = Win32.w(f); Fiddle::Pointer[s].tap { |p| p.instance_variable_set(:@keep, s) } }
      arr = Fiddle::Pointer.malloc(8 * bufs.size, Fiddle::RUBY_FREE)
      arr[0, 8 * bufs.size] = bufs.map(&:to_i).pack('Q<*')
      return [] unless Rm.RmRegisterResources(sess, bufs.size, arr, 0, nil, 0, nil).zero?

      need = Fiddle::Pointer.malloc(4, Fiddle::RUBY_FREE)
      cnt = Fiddle::Pointer.malloc(4, Fiddle::RUBY_FREE)
      reason = Fiddle::Pointer.malloc(4, Fiddle::RUBY_FREE)
      n = 64
      3.times do
        info = Fiddle::Pointer.malloc(INFO_SIZE * n, Fiddle::RUBY_FREE)
        cnt[0, 4] = [n].pack('L<')
        rc = Rm.RmGetList(sess, need, cnt, info, reason)
        if rc == 234 # ERROR_MORE_DATA
          n = need[0, 4].unpack1('L<') + 8
          next
        end
        return [] unless rc.zero?

        got = cnt[0, 4].unpack1('L<')
        return (0...got).map { |i| info[i * INFO_SIZE, 4].unpack1('L<') }
      end
      []
    ensure
      Rm.RmEndSession(sess)
    end
  rescue StandardError
    []
  end

  # Процессы, мешающие удалить paths. guard: nil — можно завершать, иначе причина, почему нельзя.
  def self.find(paths)
    procs = processes
    dirs = paths.map { |p| p.tr('/', '\\').chomp('\\').downcase }
    pids = procs.values.select do |pr|
      e = pr.exe.downcase
      !e.empty? && dirs.any? { |d| e == d || e.start_with?("#{d}\\") }
    end.map(&:pid)
    pids |= rm_pids(files_under(paths))
    mine = ancestors(Process.pid, procs) << Process.pid
    pids.uniq.filter_map do |pid|
      pr = procs[pid] or next
      pr.guard = if mine.include?(pid) then 'это сам Мусорщик'
                 elsif SYSTEM.include?(pr.name.downcase) || pid <= 4 then 'системный процесс Windows'
                 elsif keep_family?(pid, procs) then 'программа из вашего списка keep.txt'
                 end
      pr
    end
  end

  # Процессы, чей exe лежит внутри path (быстро, без перебора файлов)
  def self.running_from(path, procs = processes)
    d = path.tr('/', '\\').chomp('\\').downcase
    procs.values.select { |pr| (e = pr.exe.downcase) != '' && (e == d || e.start_with?("#{d}\\")) }
  end

  def self.ancestors(pid, procs)
    out = []
    seen = {}
    while (pr = procs[pid]) && !seen[pid]
      seen[pid] = true
      pid = pr.parent
      out << pid
    end
    out
  end

  # Программы, которые нельзя завершать и чьи файлы лучше не удалять: имена exe по строкам
  # в %APPDATA%\Musorshchik\keep.txt (файл создаёт сам пользователь, его может не быть)
  def self.keep_names
    File.readlines(File.join(ENV['APPDATA'].to_s, 'Musorshchik', 'keep.txt'), encoding: 'BOM|UTF-8')
        .map { |l| l.strip.downcase }.reject(&:empty?)
  rescue SystemCallError
    []
  end

  # Сам процесс или его родители — из списка keep.txt
  def self.keep_family?(pid, procs, names = keep_names)
    return false if names.empty?

    ([pid] + ancestors(pid, procs)).any? { |x| names.include?(procs[x]&.name.to_s.downcase) }
  end

  # [завершённые, не удалось]
  def self.kill(list)
    ok = []
    bad = []
    list.each do |pr|
      next bad << pr if pr.guard

      begin
        Process.kill(:KILL, pr.pid)
        ok << pr
      rescue StandardError
        bad << pr
      end
    end
    sleep 0.7 unless ok.empty? # дать Windows отпустить файлы
    [ok, bad]
  end

  def self.describe(pr)
    where = pr.exe.empty? ? '' : " — #{pr.exe}"
    "#{pr.name} (PID #{pr.pid})#{where}"
  end
end
