# frozen_string_literal: true
# «Что удалить»: личные файлы, которые обычно не жалко. Только подсказки, решает человек.
require_relative 'user_files'
require_relative 'plural'

module Advice
  DAY = 86_400
  MB = 1024 * 1024
  INSTALLER = %w[exe msi msix msixbundle appx appxbundle].freeze
  ARCHIVE = %w[zip rar 7z tar gz bz2 xz zst cab].freeze
  IMAGE = %w[iso img esd wim dmg].freeze
  PARTIAL = %w[crdownload part partial download opdownload].freeze
  # базы данных, почта, диски виртуальных машин: большие и старые, но удалять их опасно
  NEVER = %w[mdf ldf ndf bak sqlite db pst ost vhd vhdx vmdk vdi qcow2 kdbx key pfx].freeze

  # Причина, почему файл можно удалить, или nil. age — сколько секунд файл не менялся.
  def self.reason(path, size, age)
    ext = File.extname(path).delete('.').downcase
    return nil if NEVER.include?(ext)

    days = age / DAY
    if PARTIAL.include?(ext)
      return days >= 7 ? "недокачанный файл, #{ago(days)}" : nil
    end
    return "старый установщик в Загрузках, #{ago(days)}" if INSTALLER.include?(ext) && path.match?(UserFiles::DOWNLOADS) && days >= 30
    return "образ диска, #{ago(days)}" if IMAGE.include?(ext) && size >= 100 * MB && days >= 30
    return "архив, #{ago(days)}" if ARCHIVE.include?(ext) && size >= 20 * MB && days >= 90
    return "большой файл, #{ago(days)}" if size >= 500 * MB && days >= 180

    nil
  end

  def self.ago(days)
    days = days.to_i
    if days >= 365
      n = days / 365
      "не менялся #{n} #{Plural.pick(n, 'год', 'года', 'лет')}"
    elsif days >= 60
      n = days / 30
      "не менялся #{n} #{Plural.pick(n, 'месяц', 'месяца', 'месяцев')}"
    else
      "не менялся #{days} #{Plural.pick(days, 'день', 'дня', 'дней')}"
    end
  end

  # Самые большие — первыми
  def self.find(root, now: Time.now, installed: UserFiles.install_dirs, limit: 1000)
    out = []
    UserFiles.each(root, installed: installed) do |node, path|
      # сначала дешёвая проверка по имени и размеру, на диск — только за подходящими
      next unless reason(path, node.size, 100 * 365 * DAY)

      it = UserFiles.item(node, path) or next
      it.reason = reason(path, it.size, now - it.mtime) or next
      out << it
    end
    out.sort_by { |i| -i.size }.first(limit)
  end
end
