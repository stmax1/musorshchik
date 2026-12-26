# frozen_string_literal: true
# Две ошибки ocran 1.5.1 в значке exe: в файл попадали не те размеры, и Windows не видела крупный значок.
# Правим установленный гем; повторный запуск ничего не меняет.
file = File.join(Gem::Specification.find_by_name('ocran').gem_dir, 'lib/ocran/ed_icon.rb')
src = File.read(file, encoding: 'UTF-8').gsub("\r\n", "\n")

unless src.include?('self.class.new(entry.tail)')
  src.sub!('entry = self.class.new(tail)', 'entry = self.class.new(entry.tail)') or abort 'ocran изменился: проверьте Successive#each'
end
unless src.include?('packed.bytesize')
  # запись группы значков занимает 14 байт без выравнивания, структура Fiddle — 16
  src.sub!(/^ *group_icon = GroupIcon\.new.*?^          end\n/m, <<~RUBY.gsub(/^/, ' ' * 10)) or abort 'ocran изменился: проверьте update_icon'
    packed = [0, icon_file.ResourceType, icon_file.ImageCount].pack("v3")
    icon_entries.each_with_index do |icon, i|
      packed << [icon.Width, icon.Height, icon.Colors, icon.Reserved, icon.Planes, icon.BitsPerPixel,
                 icon.ImageSize, 101 + i].pack("C4v2Vv")
    end
  RUBY
  src.sub!('LANGID, group_icon, group_icon.size)', 'LANGID, Fiddle::Pointer[packed], packed.bytesize)') or abort 'ocran изменился: проверьте RT_GROUP_ICON'
end
File.write(file, src, mode: 'wb')
puts "ocran: значок исправлен (#{file})"