# frozen_string_literal: true
# Рабочий процесс быстрого режима: получает на stdin [буква, размер записи, сектор, [[pos, len, idx], ...]],
# читает эти куски $MFT с тома, разбирает и отдаёт результаты на stdout через Marshal.
require 'rbconfig'
# как в scanner.rb: путь главного файла с русскими буквами приходит испорченным, путь самого Ruby — нет
packed = File.join(RbConfig::TOPDIR, 'src', 'lib', 'mft.rb')
require File.exist?(packed) ? packed : File.join(File.dirname(File.expand_path(__FILE__)), 'mft.rb')

$stdin.binmode
$stdout.binmode
letter, rec_size, sector, chunks = Marshal.load($stdin.read)
h = Win32::K32Vol.CreateFileW(Win32.w("\\\\.\\#{letter}:"), 0x80000000, 0x3, nil, 3, 0, nil)
exit 2 if Win32.invalid_handle?(h)

buf_len = chunks.map { |c| c[1] }.max
buf = Fiddle::Pointer.malloc(buf_len, Fiddle::RUBY_FREE)
got = Fiddle::Pointer.malloc(4, Fiddle::RUBY_FREE)
results = chunks.map do |pos, len, idx|
  Win32::K32Vol.SetFilePointerEx(h, pos, nil, 0)
  exit 3 if Win32::K32Vol.ReadFile(h, buf, len, got, nil).zero?

  MftParse.parse(buf[0, got[0, 4].unpack1('L<')], idx, rec_size, sector)
end
Win32::K32Vol.CloseHandle(h)
$stdout.write(Marshal.dump(results))
$stdout.flush
