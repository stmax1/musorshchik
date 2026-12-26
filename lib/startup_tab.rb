# frozen_string_literal: true
# Вкладка «Автозагрузка»: галочка — включить/отключить, удаление записи, открыть папку файла.
require_relative 'startup'

module StartupTab
  def startup_tab
    vertical_box {
      horizontal_box {
        stretchy false
        @st_ms = checkbox('Показывать задачи Microsoft') {
          stretchy false
          on_toggled { load_startup }
        }
        label('') # распорка
        button('Обновить') {
          stretchy false
          on_clicked { load_startup }
        }
      }
      @st_status = label('') { stretchy false }
      @st_table = table {
        checkbox_column('Вкл') {
          editable true
          on_clicked { sort_startup(0) }
        }
        ['Название', 'Заметка', 'Где', 'Что запускается'].each_with_index do |t, i|
          text_column(t) { on_clicked { sort_startup(i + 1) } }
        end
        cell_rows []
        sortable false
        selection_mode :zero_or_one
        on_selection_changed do |_t, sel, _a, _r|
          r = sel.is_a?(Array) ? sel.first : sel
          @st_cur = r && r >= 0 ? @st_items[r] : nil
          @st_info.text = @st_cur ? Fmt.short("#{@st_cur.name}: #{@st_cur.command}", 160) : 'Выберите запись.'
        end
        on_edited { |row, data| startup_toggled(row, data) }
      }
      @st_table.define_singleton_method(:cell_row_for) { |row| super(row) || [false, '', '', '', ''] }
      @st_info = label('Галочка «Вкл» — запускать вместе с Windows. Снятая галочка = «Отключено», как в Диспетчере задач.') {
        stretchy false
      }
      horizontal_box {
        stretchy false
        button('Удалить из автозагрузки') { on_clicked { startup_remove } }
        button('Открыть папку файла') { on_clicked { startup_open_dir } }
      }
    }
  end

  def init_startup
    @st_items = []
    @st_rows = []
    load_startup
  end

  def load_startup
    items = Startup.list(include_microsoft: @st_ms.checked?)
    order = ->(i) { [i.suspicious? ? 0 : (i.missing? ? 1 : 2), i.kind == :task ? 1 : 0, i.name.downcase] }
    @st_items = items.sort_by(&order)
    show_startup
    bad = @st_items.count(&:suspicious?)
    broken = @st_items.count(&:missing?)
    @st_status.text = "Записей: #{@st_items.size}, включено: #{@st_items.count(&:enabled)}" +
                      (bad.positive? ? ", ⚠ подозрительных: #{bad}" : '') +
                      (broken.positive? ? ", битых: #{broken}" : '')
  rescue StandardError => e
    @st_status.text = "Не удалось прочитать автозагрузку: #{e.message}"
  end

  STARTUP_KEYS = [->(i) { i.enabled ? 1 : 0 }, ->(i) { i.name.downcase }, ->(i) { i.note.to_s.empty? ? nil : i.note.downcase },
                  ->(i) { i.where_text.downcase }, ->(i) { i.command.to_s.downcase }].freeze

  def sort_startup(col)
    sort_toggle(:startup, @st_table, col, col.zero?)
    show_startup
  end

  def show_startup
    if (col, desc = sort_state(:startup))
      @st_items = @st_items.values_at(*Sorting.order(@st_items, desc, &STARTUP_KEYS[col]))
    end
    @st_rows = @st_items.map { |i| [i.enabled, i.name, i.note, i.where_text, i.command] }
    @st_table.selection = []
    @st_table.cell_rows = @st_rows
    @st_cur = nil
  end

  def startup_toggled(row, data)
    item = @st_items[row]
    return unless item && data.is_a?(Array)

    on = data[0] ? true : false
    return if on == item.enabled

    Startup.set_enabled(item, on)
    @st_status.text = "«#{item.name}»: #{on ? 'включено' : 'отключено'}."
  rescue StandardError => e
    data[0] = item.enabled
    @st_table.cell_rows = @st_rows
    say("Не удалось изменить «#{item.name}»:\n#{e.message}")
  end

  # Выбранная запись: берём из самой таблицы — после обновления списка подсветка строки остаётся,
  # а событие выбора повторно не приходит
  def st_selected
    sel = @st_table.selection
    r = sel.is_a?(Array) ? sel.first : sel
    @st_cur = r && r >= 0 ? @st_items[r] : nil
  end

  def startup_remove
    item = st_selected
    return say('Сначала выберите запись.') unless item
    how = case item.kind
          when :task then 'Задача планировщика будет удалена (копия .xml сохранится).'
          when :folder_cu, :folder_all then 'Ярлык уйдёт в Корзину.'
          else 'Запись реестра будет удалена (копия .reg сохранится).'
          end
    what = item.suspicious? ? 'Подозрительная команда удаляется целиком — после этого она больше не запустится.' : 'Сама программа останется установленной, просто не будет стартовать с Windows.'
    return unless ask("Убрать «#{item.name}» из автозагрузки?\n\n#{item.command}\n\n#{how}\n#{what}")

    Startup.remove(item, backup_dir)
    load_startup
  rescue StandardError => e
    say("Не удалось убрать «#{item.name}»:\n#{e.message}")
  end

  def startup_open_dir
    item = st_selected
    return say('Сначала выберите запись.') unless item

    t = item.target.to_s
    if File.exist?(t)
      Win32.show_in_explorer(t)
    elsif item.file
      Win32.show_in_explorer(item.file)
    else
      say("Файл не найден:\n#{t}")
    end
  end
end
