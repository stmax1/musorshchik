# frozen_string_literal: true
# Склонение после числа: 1 файл, 2 файла, 5 файлов, 11 файлов, 21 файл.
module Plural
  def self.pick(n, one, few, many)
    d = n.abs % 100
    return many if d.between?(11, 14)

    case d % 10
    when 1 then one
    when 2..4 then few
    else many
    end
  end
end
