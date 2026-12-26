# frozen_string_literal: true
# Быстрое сканирование NTFS: читаем $MFT тома напрямую (нужны права администратора).
# Разбор записей идёт параллельно в нескольких процессах Ruby (lib/mft_worker.rb).
# Интерфейс как у FsScanner: run, root, files_count, bytes, current, done?, cancel!, errors, elapsed.
require 'etc'
require_relative 'fs_tree'

module Win32
  module K32Vol
    extend Fiddle::Importer
    dlload 'kernel32.dll'
    extern 'void* CreateFileW(void*, unsigned int, unsigned int, void*, unsigned int, unsigned int, void*)'
    extern 'int ReadFile(void*, void*, unsigned int, void*, void*)'
    extern 'int SetFilePointerEx(void*, long long, void*, unsigned int)'
    extern 'int CloseHandle(void*)'
  end

  def self.fs_name(root)
    buf = Fiddle::Pointer.malloc(64, Fiddle::RUBY_FREE)
    ok = K32.GetVolumeInformationW(w(root), nil, 0, nil, nil, nil, buf, 32)
    return '' if ok.zero?

    s = buf[0, 64].force_encoding(UTF16)
    s[0, s.index(NUL16) || 0].encode(Encoding::UTF_8)
  rescue StandardError
    ''
  end
end

# Разбор пачки записей MFT (чистые функции; вызывается в рабочих процессах).
module MftParse
  REF_MASK = 0xFFFFFFFFFFFF
  FILE_SIG = 0x454C4946 # "FILE"
  SMALL_FILE = FsScanner::SMALL_FILE

  # Восстановление последних 2 байт каждого сектора записи (Update Sequence Array)
  def self.fixup!(s, o, sector)
    usa = o + s.unpack1('S<', offset: o + 4)
    cnt = s.unpack1('S<', offset: o + 6)
    i = 1
    while i < cnt
      s.setbyte(o + i * sector - 2, s.getbyte(usa + 2 * i))
      s.setbyte(o + i * sector - 1, s.getbyte(usa + 2 * i + 1))
      i += 1
    end
  end

  # Возвращает [idx0, n, par[], size[], kind[] (0 нет, 1 файл, 2 папка), names{i=>имя}, ext[[base,size,par,name]], files, dirs, bytes]
  def self.parse(data, idx0, rs, sector)
    n = data.bytesize / rs
    par = Array.new(n)
    size = Array.new(n, 0)
    kind = Array.new(n, 0)
    names = {}
    ext = []
    files = dirs = bytes = 0
    k = 0
    while k < n
      o = k * rs
      if data.unpack1('L<', offset: o) == FILE_SIG
        flags = data.unpack1('S<', offset: o + 0x16)
        if flags.anybits?(1)
          fixup!(data, o, sector)
          i = idx0 + k
          base = data.unpack1('Q<', offset: o + 0x20) & REF_MASK
          a = o + data.unpack1('S<', offset: o + 0x14)
          stop = o + rs
          pr = nil
          npos = nil
          nlen = 0
          sz = nil
          while a + 8 <= stop
            type = data.unpack1('L<', offset: a)
            break if type == 0xFFFFFFFF || type.zero?

            len = data.unpack1('L<', offset: a + 4)
            break if len.zero? || a + len > stop

            if type == 0x30
              if npos.nil?
                v = a + data.unpack1('S<', offset: a + 0x14)
                if data.getbyte(v + 0x41) != 2 # пропускаем короткие DOS-имена 8.3
                  pr = data.unpack1('Q<', offset: v) & REF_MASK
                  nlen = data.getbyte(v + 0x40)
                  npos = v + 0x42
                end
              end
            elsif type == 0x80 && sz.nil? && data.getbyte(a + 9).zero?
              if data.getbyte(a + 8).zero?
                sz = data.unpack1('L<', offset: a + 0x10)
              elsif data.unpack1('Q<', offset: a + 0x10).zero?
                sz = data.unpack1('Q<', offset: a + 0x30)
              end
            end
            a += len
          end

          if base != 0 && base != i
            # запись-продолжение (сильно фрагментированный файл): данные относятся к base
            ext << [base, sz, pr, npos && name_at(data, npos, nlen)]
          elsif flags.anybits?(2)
            kind[k] = 2
            par[k] = pr
            dirs += 1
            names[i] = name_at(data, npos, nlen) if npos
          else
            kind[k] = 1
            par[k] = pr
            s = sz || 0
            size[k] = s
            files += 1
            bytes += s
            # sz.nil? — $DATA в записи-продолжении, размер узнаем позже: имя берём сразу
            names[i] = name_at(data, npos, nlen) if npos && (s >= SMALL_FILE || sz.nil?)
          end
        end
      end
      k += 1
    end
    [idx0, n, par, size, kind, names, ext, files, dirs, bytes]
  end

  def self.name_at(d, pos, nchars)
    d.byteslice(pos, nchars * 2).force_encoding(Encoding::UTF_16LE)
     .encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
  end
end

class MftScanner
  GENERIC_READ = 0x80000000
  SHARE_RW = 0x3
  OPEN_EXISTING = 3
  ROOT_REC = 5
  CHUNK = 4 * 1024 * 1024
  SMALL_FILE = FsScanner::SMALL_FILE

  attr_reader :root, :files_count, :dirs_count, :bytes, :errors, :current, :elapsed

  # Можно ли быстро: корень диска, NTFS, есть права администратора
  def self.available?(path)
    path =~ /\A([A-Za-z]):\\?\z/ && Win32.admin? && Win32.fs_name("#{Regexp.last_match(1)}:\\") == 'NTFS'
  end

  def initialize(path)
    @letter = path[0].upcase
    @root = FsNode.new("#{@letter}:\\", nil, true)
    @files_count = 0
    @dirs_count = 0
    @bytes = 0
    @errors = 0
    @current = 'чтение MFT…'
    @cancel = false
    @done = false
  end

  def cancel! = (@cancel = true)
  def cancelled? = @cancel
  def done? = @done

  def run
    t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    @h = Win32::K32Vol.CreateFileW(Win32.w("\\\\.\\#{@letter}:"), GENERIC_READ, SHARE_RW, nil, OPEN_EXISTING, 0, nil)
    raise "нет доступа к тому #{@letter}: (нужны права администратора)" if Win32.invalid_handle?(@h)

    read_boot
    runs = mft_runs
    @total = runs.sum { |_lcn, len| len } * @cluster / @rec_size
    @par = Array.new(@total)
    @size = Array.new(@total, 0)
    @kind = Array.new(@total, 0)
    @name = Array.new(@total)
    @ext = []
    @done_recs = 0
    chunks = []
    idx = 0
    runs.each do |lcn, len|
      pos = lcn * @cluster
      left = len * @cluster
      while left.positive?
        n = [left, CHUNK].min
        chunks << [pos, n, idx]
        idx += n / @rec_size
        pos += n
        left -= n
      end
    end
    begin
      parse_multiproc(chunks)
    rescue StandardError => e
      warn "параллельный разбор не вышел (#{e.message}), разбираю в один поток"
      @done_recs = 0
      @files_count = @dirs_count = @bytes = 0
      chunks.each do |pos, n, i0|
        break if @cancel

        merge(MftParse.parse(read_at(pos, n), i0, @rec_size, @sector))
      end
    end
    @current = 'строю дерево…'
    build_tree(idx) unless @cancel
    @elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
  ensure
    Win32::K32Vol.CloseHandle(@h) if @h && !Win32.invalid_handle?(@h)
    @done = true
  end

  private

  WORKER = File.join(__dir__, 'mft_worker.rb')

  # Разбор в N отдельных процессах Ruby (в одном процессе Ruby считает на одном ядре).
  # Каждый процесс сам читает свои куски тома и возвращает результат через Marshal.
  def parse_multiproc(chunks)
    nw = (Etc.nprocessors - 2).clamp(1, 8)
    nw = 1 if chunks.size < 8
    # rubyw.exe — без консольного окна (ruby.exe открыл бы по чёрному окну на каждый процесс)
    ruby = [File.join(RbConfig::CONFIG['bindir'], 'rubyw.exe'),
            File.join(RbConfig::CONFIG['bindir'], 'ruby.exe')].find { |x| File.exist?(x) }
    raise 'нет ruby.exe для рабочих процессов' unless ruby && File.exist?(WORKER)

    @current = "чтение MFT в #{nw} процессах…"
    groups = Array.new(nw) { [] }
    chunks.each_with_index { |ch, k| groups[k % nw] << ch }
    readers = groups.map do |g|
      io = IO.popen([ruby, File.basename(WORKER)], 'r+b', chdir: File.dirname(WORKER)) # имя без пути, см. tools\launcher.cs
      io.write(Marshal.dump([@letter, @rec_size, @sector, g]))
      io.close_write
      Thread.new { [io.read, io.close, $?] }
    end
    readers.each do |t|
      out, _c, st = t.value
      raise "рабочий процесс завершился с ошибкой (#{st&.exitstatus})" unless st&.success? && out && !out.empty?

      Marshal.load(out).each { |res| merge(res) }
    end
  end
  def merge(res)
    i0, n, par, size, kind, names, ext, files, dirs, bytes = res
    @par[i0, n] = par
    @size[i0, n] = size
    @kind[i0, n] = kind
    names.each { |i, nm| @name[i] = nm }
    @ext.concat(ext)
    @files_count += files
    @dirs_count += dirs
    @bytes += bytes
    @done_recs += n
    @current = "чтение MFT: #{@done_recs * 100 / @total}%"
  end

  def read_at(offset, len)
    Win32::K32Vol.SetFilePointerEx(@h, offset, nil, 0)
    buf = Fiddle::Pointer.malloc(len, Fiddle::RUBY_FREE)
    got = Fiddle::Pointer.malloc(4, Fiddle::RUBY_FREE)
    ok = Win32::K32Vol.ReadFile(@h, buf, len, got, nil)
    raise "ошибка чтения тома #{@letter}:" if ok.zero?

    buf[0, got[0, 4].unpack1('L<')]
  end

  def read_boot
    b = read_at(0, 512)
    raise 'не NTFS' unless b[3, 4] == 'NTFS'

    @sector = b.unpack1('S<', offset: 0x0B)
    @cluster = @sector * b.getbyte(0x0D)
    @mft_lcn = b.unpack1('q<', offset: 0x30)
    cpr = b.unpack1('c', offset: 0x40)
    @rec_size = cpr.negative? ? 1 << -cpr : cpr * @cluster
  end

  # Где на диске лежит сам $MFT: читаем запись 0 и её runlist атрибута $DATA
  def mft_runs
    rec = read_at(@mft_lcn * @cluster, [@rec_size, @cluster].max)[0, @rec_size].b
    MftParse.fixup!(rec, 0, @sector)
    a = rec.unpack1('S<', offset: 0x14)
    loop do
      type = rec.unpack1('L<', offset: a)
      raise 'в записи $MFT нет $DATA' if type == 0xFFFFFFFF

      len = rec.unpack1('L<', offset: a + 4)
      return decode_runs(rec, a + rec.unpack1('S<', offset: a + 0x20)) if type == 0x80 && rec.getbyte(a + 9).zero?

      a += len
    end
  end

  def decode_runs(s, p)
    runs = []
    lcn = 0
    loop do
      hdr = s.getbyte(p)
      break if hdr.nil? || hdr.zero?

      ln = hdr & 0x0F
      lo = hdr >> 4
      len = le_uint(s, p + 1, ln)
      lcn += le_int(s, p + 1 + ln, lo)
      runs << [lcn, len] if lo.positive? # lo == 0 — разреженный кусок, данных нет
      p += 1 + ln + lo
    end
    runs
  end

  def le_uint(s, p, n)
    v = 0
    n.times { |i| v |= s.getbyte(p + i) << (8 * i) }
    v
  end

  def le_int(s, p, n)
    return 0 if n.zero?

    v = le_uint(s, p, n)
    v -= 1 << (8 * n) if v[8 * n - 1] == 1
    v
  end

  def build_tree(nrec)
    # данные из записей-продолжений
    @ext.each do |base, sz, pr, nm|
      next if base >= nrec

      @size[base] = sz if sz && @size[base].zero?
      if @par[base].nil? && pr
        @par[base] = pr
        @name[base] ||= nm
      end
    end
    nodes = Array.new(nrec)
    nodes[ROOT_REC] = @root
    kind = @kind
    par = @par
    # 1) папки
    i = 0
    while i < nrec
      nodes[i] = FsNode.new(@name[i] || "#папка #{i}", nil, true) if kind[i] == 2 && i != ROOT_REC && par[i]
      i += 1
    end
    i = 0
    while i < nrec
      n = nodes[i]
      if n && i != ROOT_REC
        p = nodes[par[i]]
        p = @root if p.nil? || p.equal?(n)
        n.parent = p
        p.children << n
      end
      i += 1
    end
    # 2) файлы: большие — узлами, мелкие — суммой на папку
    small_size = {}.compare_by_identity
    small_cnt = {}.compare_by_identity
    size = @size
    i = 0
    while i < nrec
      if kind[i] == 1 && (pr = par[i])
        p = nodes[pr] || @root
        sz = size[i]
        p.size += sz
        p.files += 1
        if sz >= SMALL_FILE
          p.children << FsNode.new(@name[i] || "#файл #{i}", p, false, sz)
        else
          small_size[p] = (small_size[p] || 0) + sz
          small_cnt[p] = (small_cnt[p] || 0) + 1
        end
      end
      i += 1
    end
    small_cnt.each do |p, cnt|
      v = FsNode.new("[мелкие файлы: #{cnt}]", p, false, small_size[p])
      v.files = cnt
      v.virtual = true
      p.children << v
    end
    # 3) итоги снизу вверх: порядок обхода в глубину, затем с конца
    order = []
    stack = [@root]
    until stack.empty?
      n = stack.pop
      order << n
      n.children.each { |c| stack << c if c.dir? }
    end
    order.reverse_each do |n|
      p = n.parent
      next unless p

      p.size += n.size
      p.files += n.files
      p.dirs += n.dirs + 1
    end
    order.each { |n| n.children.sort_by! { |c| -c.size } }
    @bytes = @root.size
    @par = @size = @kind = @name = @ext = nil # массивы больше не нужны
  end
end
