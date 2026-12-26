# frozen_string_literal: true
# Сортировка таблиц по клику на заголовок. Строка таблицы связана со своим файлом только номером,
# поэтому порядок считается один раз (order) и применяется и к файлам, и к строкам с галочками.
module Sorting
  # Новый порядок: массив старых номеров. Равные остаются в прежнем порядке, пустые значения — в конце.
  def self.order(items, desc, &key)
    keys = items.map(&key)
    (0...items.size).sort do |a, b|
      x = keys[a]
      y = keys[b]
      c = if x.nil? || y.nil?
            (x.nil? ? 1 : 0) <=> (y.nil? ? 1 : 0)
          else
            desc ? y <=> x : x <=> y
          end
      c.zero? ? a <=> b : c
    end
  end

  # Запомненная сортировка таблицы: [столбец, по убыванию] или nil
  def sort_state(name) = (@sorts ||= {})[name]

  # Клик по заголовку: первый раз — по возрастанию (размеры и даты сразу по убыванию), второй — наоборот
  def sort_toggle(name, table, col, desc_first)
    cur, desc = sort_state(name)
    @sorts[name] = [col, cur == col ? !desc : desc_first]
    sort_arrow(table, *@sorts[name])
  end

  def sort_arrow(table, col, desc)
    table.columns.size.times { |i| ::LibUI.table_header_set_sort_indicator(table.libui, i, i == col ? (desc ? 2 : 1) : 0) }
  end
end