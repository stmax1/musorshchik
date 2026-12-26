# frozen_string_literal: true
# Вкладка «Очистка»: анализ по категориям, галочки, очистка отмеченного.
require_relative 'cleaner'

module CleanerTab
  def cleaner_tab
    vertical_box {
      horizontal_box {
        stretchy false
        @cl_analyze_btn = button('🔎 Анализ') {
          stretchy false
          on_clicked { cleaner_analyze }
        }
        @cl_clean_btn = button('🧹 Очистить отмеченное') {
          stretchy false
          on_clicked { cleaner_clean }
        }
        button('☑ Отметить всё') {
          stretchy false
          on_clicked { cleaner_check_all(true) }
        }
        button('☐ Снять всё') {
          stretchy false
          on_clicked { cleaner_check_all(false) }
        }
        label('')
      }
      @cl_status = label('Нажмите «Анализ» — программа посчитает, сколько места можно освободить. Ничего не удаляется.') {
        stretchy false
      }
      @cl_table = table {
        checkbox_column('☑') {
          editable true
          on_clicked { cleaner_check_all(!(@cl_rows || []).all?(&:first)) } # клик по заголовку — все/ничего
        }
        text_column('Что')
        text_column('Размер')
        text_column('Файлов')
        text_column('Пояснение')
        cell_rows []
        sortable false
        selection_mode :zero_or_one
        on_edited { |_row, _data| cleaner_update_total }
      }
      @cl_table.define_singleton_method(:cell_row_for) { |row| super(row) || [false, '', '', '', ''] }
      label('Очистка удаляет НАВСЕГДА (не в Корзину), но только служебные файлы из перечисленных папок. ' \
            'Занятые файлы пропускаются.') { stretchy false }
    }
  end

  def init_cleaner
    @cl_cats = Cleaner.categories
    @cl_cats.each { |c| c.checked = c.default }
    @cl_rows = @cl_cats.map { |c| [c.checked, c.name, '—', '', c.hint] }
    @cl_table.cell_rows = @cl_rows
  end

  def cleaner_check_all(on)
    return unless @cl_rows

    @cl_rows = @cl_rows.map { |r| [on] + r[1..] } # новый массив — иначе таблица не перерисуется
    @cl_table.cell_rows = @cl_rows
    cleaner_update_total
  end

  # пересчитать «можно освободить» по текущим галочкам
  def cleaner_update_total
    return unless @cl_cats&.any?(&:bytes)

    total = @cl_cats.each_with_index.sum { |c, i| @cl_rows[i] && @cl_rows[i][0] ? c.bytes.to_i : 0 }
    @cl_status.text = "Можно освободить (отмечено): #{Fmt.size(total)}. Всего найдено: #{Fmt.size(@cl_cats.sum { |c| c.bytes.to_i })}."
  end

  def cleaner_busy? = @cl_job&.alive?

  def cleaner_analyze
    return if cleaner_busy?

    @cl_cats = Cleaner.categories.each_with_index.map do |c, i|
      c.checked = @cl_rows[i] ? @cl_rows[i][0] : c.default
      c
    end
    @cl_status.text = 'Считаю…'
    cats = @cl_cats
    @cl_job = Thread.new { cats.each { |c| Cleaner.analyze(c) } }
    cleaner_wait do
      show_cleaner
      total = cats.select(&:checked).sum { |c| c.bytes.to_i }
      @cl_status.text = "Можно освободить (отмечено): #{Fmt.size(total)}. Всего найдено: #{Fmt.size(cats.sum { |c| c.bytes.to_i })}." +
                        (@admin ? '' : '  Без прав администратора системные папки почистить не выйдет.')
    end
  end

  def show_cleaner
    @cl_rows = @cl_cats.map do |c|
      [c.checked, c.name, c.bytes ? Fmt.size(c.bytes) : '—', c.files ? Fmt.count(c.files) : '', c.hint]
    end
    @cl_table.cell_rows = @cl_rows
  end

  def cleaner_wait(&done)
    th = @cl_job
    Glimmer::LibUI.timer(0.3) do
      next nil if th.alive?

      begin
        th.value
        done.call
      rescue StandardError => e
        @cl_status.text = "Ошибка: #{e.message}"
      end
      false
    end
  end

  def cleaner_clean
    return if cleaner_busy?
    return say('Сначала нажмите «Анализ».') if @cl_cats.nil? || @cl_cats.all? { |c| c.bytes.nil? }

    @cl_cats.each_with_index { |c, i| c.checked = @cl_rows[i] && @cl_rows[i][0] }
    sel = @cl_cats.select { |c| c.checked && c.bytes.to_i.positive? }
    return say('Ничего не отмечено (или в отмеченном пусто).') if sel.empty?

    list = sel.map { |c| "• #{c.name} — #{Fmt.size(c.bytes)}" }.join("\n")
    total = sel.sum(&:bytes)
    return unless ask("Удалить НАВСЕГДА:\n\n#{list}\n\nИтого: #{Fmt.size(total)}.\n\nЛичные файлы не затрагиваются. Продолжить?")

    @cl_status.text = 'Очищаю…'
    results = {}
    @cl_job = Thread.new { sel.each { |c| results[c.id] = Cleaner.clean(c) } }
    cleaner_wait do
      freed = results.values.sum { |r| r[0] }
      skipped = results.values.sum { |r| r[2] }
      sel.each { |c| Cleaner.analyze(c) }
      show_cleaner
      @cl_status.text = "Освобождено: #{Fmt.size(freed)}." +
                        (skipped.positive? ? " Пропущено занятых/защищённых файлов: #{Fmt.count(skipped)} (закройте браузеры и повторите)." : '')
    end
  end
end
