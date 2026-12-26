# frozen_string_literal: true
# Вкладки «Что выросло», «Что удалить» и «Дубликаты». Работают по результату сканирования вкладки «Диск».
require_relative 'snapshots'
require_relative 'advice'
require_relative 'dupes'
require_relative 'sorting'

module FilesTabs
  NEED_SCAN = 'Сначала просканируйте диск или папку на вкладке «Диск».'
  MAX_ROWS = 2000

  # ---------------- «Что выросло» ----------------
  def growth_tab
    vertical_box {
      horizontal_box {
        stretchy false
        label('Сравнить с:') { stretchy false }
        @gr_combo = combobox {
          items []
          on_selected { growth_show }
        }
      }
      @gr_status = label(NEED_SCAN) { stretchy false }
      @gr_table = table {
        %w[Папка Изменение Было Стало].each_with_index do |t, i|
          text_column(t) { on_clicked { growth_sort(i) } }
        end
        cell_rows []
        sortable false
        selection_mode :zero_or_one
      }
      horizontal_box {
        stretchy false
        button('Показать на диаграмме') { on_clicked { growth_open_chart } }
        button('Открыть в Проводнике') { on_clicked { growth_open_explorer } }
      }
      label('После каждого полного сканирования программа запоминает размеры папок. Папки могут быть вложены одна в другую.') { stretchy false }
    }
  end

  def init_growth = growth_reload

  # После сканирования: запомнить размеры и вернуть строку «с прошлого раза +3,1 ГБ» для вкладки «Диск»
  def growth_after_scan(root, fast)
    @gr_now = Snapshots.sizes(root)
    @gr_root = root.path
    @gr_snaps = Snapshots.list(@gr_root, fast)
    @gr_other = @gr_snaps.empty? && Snapshots.list(@gr_root, !fast).any?
    Snapshots.save(root, fast)
    growth_reload if tab_ready?(:growth)
    return '' if @gr_snaps.empty?

    was = Snapshots.load(@gr_snaps.first.file)[@gr_root].to_i
    was.zero? ? '' : ", с прошлого раза (#{snap_date(@gr_snaps.first.time)}) #{root.size == was ? 'без изменений' : signed(root.size - was)}"
  rescue SystemCallError => e
    warn e.message
    ''
  end

  def signed(bytes) = "#{bytes.negative? ? '−' : '+'}#{Fmt.size(bytes.abs)}"
  def snap_date(t) = t.strftime('%d.%m.%Y %H:%M')

  def growth_reload
    @gr_rows = []
    @gr_table.cell_rows = []
    snaps = @gr_snaps || []
    ::LibUI.combobox_clear(@gr_combo.libui) # пустой список glimmer пропускает и оставил бы старые даты
    @gr_combo.items = snaps.map { |s| snap_date(s.time) }
    if @gr_now.nil?
      @gr_status.text = NEED_SCAN
    elsif snaps.empty?
      @gr_status.text = if @gr_other
                          "#{@gr_root}: прошлые сканирования были в другом режиме (⚡ быстрый / обычный), их размеры не сравнить. Это сканирование запомнено."
                        else
                          "#{@gr_root}: это сканирование первое, оно запомнено. Сравнение появится после следующего."
                        end
    else
      @gr_combo.selected = 0
      growth_show
    end
  end

  def growth_show
    i = @gr_combo.selected
    snap = i && i >= 0 ? @gr_snaps&.[](i) : nil
    return unless snap

    before = Snapshots.load(snap.file)
    @gr_rows = Snapshots.diff(before, @gr_now, @gr_root).first(MAX_ROWS)
    growth_fill
    total = @gr_now[@gr_root].to_i - before[@gr_root].to_i
    @gr_status.text = "#{@gr_root} с #{snap_date(snap.time)}: #{signed(total)}. " +
                      (@gr_rows.empty? ? 'Папок, изменившихся на 20 МБ и больше, нет.' : 'Показаны изменения от 20 МБ.')
  rescue SystemCallError => e
    @gr_status.text = "Не удалось прочитать прошлое сканирование: #{e.message}"
  end

  GROWTH_KEYS = [->(c) { c.path.downcase }, ->(c) { c.delta }, ->(c) { c.before.to_i }, ->(c) { c.after.to_i }].freeze

  def growth_fill
    if (col, desc = sort_state(:growth))
      @gr_rows = @gr_rows.values_at(*Sorting.order(@gr_rows, desc, &GROWTH_KEYS[col]))
    end
    @gr_table.selection = []
    @gr_table.cell_rows = @gr_rows.map do |c|
      [c.path, signed(c.delta), c.before ? Fmt.size(c.before) : 'не было или < 10 МБ', c.after ? Fmt.size(c.after) : 'нет или < 10 МБ']
    end
  end

  def growth_sort(col)
    return unless @gr_rows

    sort_toggle(:growth, @gr_table, col, col.positive?)
    growth_fill
  end

  def growth_selected
    r = table_row(@gr_table)
    c = r && (@gr_rows || [])[r]
    say('Сначала выберите папку в таблице.') unless c
    c
  end

  def growth_open_explorer
    c = growth_selected or return
    File.exist?(c.path) ? Win32.show_in_explorer(c.path) : say("Этой папки уже нет:\n#{c.path}")
  end

  def growth_open_chart
    c = growth_selected or return
    node = node_at(c.path)
    return say("Этой папки уже нет:\n#{c.path}") unless node

    @kind_filter = nil
    navigate_into(node)
    select_tab(:disk)
  end

  # Узел дерева по пути
  def node_at(path)
    return nil unless @root
    return @root if path == @root.path

    base = @root.path.end_with?('\\') ? @root.path : "#{@root.path}\\"
    return nil unless path.start_with?(base)

    path[base.size..].split('\\').reduce(@root) do |n, name|
      n.children&.find { |c| c.dir? && c.name == name } or return nil
    end
  end

  # ---------------- общая таблица файлов с галочками ----------------
  # Состояние каждой вкладки: таблица, надпись, файлы (UserFiles::Item) и строки
  Pick = Struct.new(:table, :status, :items, :rows, :summary, :job, :hint, :keys, keyword_init: true)

  BY_NAME = ->(i) { File.basename(i.path).downcase }
  BY_SIZE = ->(i) { i.size }
  BY_TIME = ->(i) { i.mtime.to_f }
  BY_DIR = ->(i) { File.dirname(i.path).downcase }

  def pick(key) = (@picks ||= {})[key] ||= Pick.new(items: [], rows: [], summary: '')

  # columns: название столбца => по чему сортировать; row: файл → ячейки
  def pick_table(key, columns, &row)
    pk = pick(key)
    pk.hint = row
    pk.keys = columns.values
    pk.table = table {
      checkbox_column('☑') {
        editable true
        on_clicked { pick_sort(key, 0) } # отмеченные — наверх
      }
      columns.keys.each_with_index { |c, i| text_column(c) { on_clicked { pick_sort(key, i + 1) } } }
      cell_rows []
      sortable false
      selection_mode :zero_or_one
      on_edited { |_r, _d| pick_total(key) }
    }
    blank = [false] + [''] * columns.size
    pk.table.define_singleton_method(:cell_row_for) { |r| super(r) || blank }
  end

  def pick_buttons(key)
    button('☐ Снять всё') { on_clicked { pick_mark(key) { false } } }
    button('Открыть в Проводнике') { on_clicked { pick_open(key) } }
    button('🗑 Удалить отмеченное в Корзину') { on_clicked { pick_delete(key) } }
  end

  def pick_fill(key, items, summary)
    pk = pick(key)
    pk.items = items
    pk.summary = summary
    pk.rows = items.map { |i| [false] + pk.hint.call(i) }
    pick_order(key)
    pick_total(key)
  end

  def pick_sort(key, col)
    pk = pick(key)
    # галочки, размер и дата — сразу по убыванию
    sort_toggle(key, pk.table, col, col.zero? || pk.keys[col - 1].call(PICK_SAMPLE).is_a?(Numeric))
    pick_order(key)
  end

  PICK_SAMPLE = UserFiles::Item.new(path: 'C:\\x', size: 1, mtime: Time.at(0), reason: '', group: 1)

  # Файлы и строки с галочками переставляем вместе: по номеру строки решается, что удалять
  def pick_order(key)
    pk = pick(key)
    if (col, desc = sort_state(key))
      by = col.zero? ? ->(i) { pk.rows[i][0] ? 1 : 0 } : ->(i) { pk.keys[col - 1].call(pk.items[i]) }
      ord = Sorting.order((0...pk.items.size).to_a, desc, &by)
      pk.items = pk.items.values_at(*ord)
      pk.rows = pk.rows.values_at(*ord)
    end
    pk.table.selection = []
    pk.table.cell_rows = pk.rows
  end

  def pick_mark(key)
    pk = pick(key)
    pk.rows = pk.rows.each_with_index.map { |r, i| [yield(pk.items[i])] + r[1..] } # новый массив, иначе таблица не перерисуется
    pk.table.cell_rows = pk.rows
    pick_total(key)
  end

  def pick_checked(key)
    pk = pick(key)
    pk.items.each_with_index.filter_map { |it, i| it if pk.rows[i] && pk.rows[i][0] }
  end

  def pick_total(key)
    sel = pick_checked(key)
    pick(key).status.text = pick(key).summary +
                            (sel.empty? ? '' : "  Отмечено: #{Fmt.files(sel.size)}, #{Fmt.size(sel.sum(&:size))}.")
  end

  def pick_open(key)
    r = table_row(pick(key).table)
    it = r && pick(key).items[r]
    it ? Win32.show_in_explorer(it.path) : say('Сначала выберите файл в таблице.')
  end

  def table_row(tbl)
    sel = tbl.selection
    r = sel.is_a?(Array) ? sel.first : sel
    r && r >= 0 ? r : nil
  end

  def pick_delete(key)
    return if pick(key).job&.alive?

    sel = pick_checked(key)
    return say('Ничего не отмечено.') if sel.empty?

    if key == :dupes
      kept = dupes_without_copy(sel)
      unless kept.empty?
        say("В этих группах отмечены все копии, а одну нужно оставить:\n\n" +
            kept.first(8).map { |g| "• #{File.basename(g[0].path)}" }.join("\n") + "\n\nСнимите галочку с той, что нужна.")
        return
      end
    end
    list = sel.first(12).map { |i| "• #{Fmt.short(i.path, 90)}" }.join("\n")
    list += "\n… и ещё #{sel.size - 12}" if sel.size > 12
    return unless ask("Переместить в Корзину #{Fmt.files(sel.size)}, #{Fmt.size(sel.sum(&:size))}?\n\n#{list}")

    done = []
    failed = []
    changed = []
    sel.each do |i|
      # файл мог измениться после поиска, а у дубликата могла пропасть оставляемая копия
      next changed << i if !UserFiles.same?(i) || (key == :dupes && !dupes_copy_left?(i, sel))

      ok = !Programs.protected_path?(i.path) && Win32.recycle(i.path) && !File.exist?(i.path)
      (ok ? done : failed) << i
    end
    pick_forget(done)
    msg = "Перемещено в Корзину: #{Fmt.files(done.size)}, #{Fmt.size(done.sum(&:size))}."
    msg += "\nНе удалось (занят или нет прав): #{failed.size}\n" + failed.first(6).map { |i| "• #{i.path}" }.join("\n") unless failed.empty?
    msg += "\nПропущено, файлы изменились после поиска: #{changed.size}" unless changed.empty?
    say(msg)
  end

  # Удалённые файлы убираем из дерева, диаграммы и обеих таблиц
  def pick_forget(done)
    return if done.empty?

    gone = done.to_h { |i| [i.path, true] }
    done.each { |i| i.node.detach! }
    @kind_cache = nil
    @selected = nil if @selected && gone[@selected.path]
    set_view(@view) if @view
    @du_groups = (@du_groups || []).map { |g| g.reject { |i| gone[i.path] } }.select { |g| g.size > 1 }
    %i[advice dupes].each do |k|
      pk = pick(k)
      next if pk.items.empty?

      checked = pick_checked(k).to_h { |i| [i.path, true] }
      items = k == :dupes ? @du_groups.flatten(1).first(MAX_ROWS) : pk.items.reject { |i| gone[i.path] }
      pick_fill(k, items, k == :dupes ? dupes_summary : advice_summary(items))
      pick_mark(k) { |i| checked[i.path] || false } if checked.any?
    end
  end

  # Новое сканирование: старые списки больше не соответствуют дереву
  def files_tabs_reset
    @dupe_finder&.cancel!
    @du_groups = []
    %i[advice dupes].each do |k|
      next unless tab_ready?(k)

      pick_fill(k, [], @root ? "#{@root.path}: просканировано. Нажмите «Найти»." : NEED_SCAN)
    end
  end

  # Долгая работа в фоне: tick — пока идёт, потом блок с результатом
  def in_background(key, work, tick = nil)
    pk = pick(key)
    pk.job = th = Thread.new { work.call }
    th.report_on_exception = false
    root = @root
    Glimmer::LibUI.timer(0.3) do
      next false unless th.equal?(pk.job)

      if th.alive?
        tick&.call
        next nil
      end
      begin
        res = th.value
        yield res if root.equal?(@root)
      rescue StandardError => e
        pk.status.text = "Ошибка: #{e.message}"
      end
      false
    end
  end

  # ---------------- «Что удалить» ----------------
  def advice_tab
    vertical_box {
      horizontal_box {
        stretchy false
        button('🔎 Найти') {
          stretchy false
          on_clicked { advice_find }
        }
        label('Большие старые файлы, архивы, образы дисков, установщики в Загрузках, недокачанное.')
      }
      pick(:advice).status = label(NEED_SCAN) { stretchy false }
      pick_table(:advice, { 'Файл' => BY_NAME, 'Размер' => BY_SIZE, 'Почему' => ->(i) { i.reason }, 'Изменён' => BY_TIME, 'Папка' => BY_DIR }) do |i|
        [File.basename(i.path), Fmt.size(i.size), i.reason, i.mtime.strftime('%d.%m.%Y'), File.dirname(i.path)]
      end
      horizontal_box {
        stretchy false
        pick_buttons(:advice)
      }
      label('Это подсказки, а не мусор: ничего не отмечено, решаете вы. Системные папки, программы и базы данных сюда не попадают.') { stretchy false }
    }
  end

  def init_advice = pick_fill(:advice, [], @root ? "#{@root.path}: нажмите «Найти»." : NEED_SCAN)

  def advice_summary(items)
    return 'Подходящих файлов не нашлось.' if items.empty?

    "Найдено: #{Fmt.files(items.size)}, #{Fmt.size(items.sum(&:size))}."
  end

  def advice_find
    return say(NEED_SCAN) unless @root
    return if pick(:advice).job&.alive?

    root = @root
    pick(:advice).status.text = 'Ищу…'
    in_background(:advice, -> { Advice.find(root) }) { |items| pick_fill(:advice, items, advice_summary(items)) }
  end

  # ---------------- «Дубликаты» ----------------
  def dupes_tab
    vertical_box {
      horizontal_box {
        stretchy false
        @du_btn = button('🔎 Найти') {
          stretchy false
          on_clicked { dupes_find }
        }
        button('☑ Отметить лишние копии') {
          stretchy false
          on_clicked { dupes_mark_extra }
        }
        label('Одинаковые по содержимому файлы от 1 МБ. Имена могут отличаться.')
      }
      pick(:dupes).status = label(NEED_SCAN) { stretchy false }
      pick_table(:dupes, { 'Группа' => ->(i) { i.group.to_s.rjust(9) }, 'Файл' => BY_NAME, 'Размер' => BY_SIZE, 'Изменён' => BY_TIME, 'Папка' => BY_DIR }) do |i|
        [i.group.to_s, File.basename(i.path), Fmt.size(i.size), i.mtime.strftime('%d.%m.%Y'), File.dirname(i.path)]
      end
      horizontal_box {
        stretchy false
        pick_buttons(:dupes)
      }
      label('Одна копия из группы всегда остаётся. Системные папки, программы и файлы, которые есть только в облаке, не проверяются.') { stretchy false }
    }
  end

  def init_dupes = pick_fill(:dupes, [], @root ? "#{@root.path}: нажмите «Найти»." : NEED_SCAN)

  def dupes_summary
    return 'Одинаковых файлов не нашлось.' if @du_groups.nil? || @du_groups.empty?

    n = @du_groups.size
    "Групп: #{n}, лишние копии занимают #{Fmt.size(DupeFinder.wasted(@du_groups))}." +
      (@du_groups.sum(&:size) > MAX_ROWS ? " Показаны первые #{MAX_ROWS} файлов." : '')
  end

  def dupes_find
    return say(NEED_SCAN) unless @root
    return @dupe_finder.cancel! if pick(:dupes).job&.alive?

    finder = @dupe_finder = DupeFinder.new(@root)
    @du_btn.text = 'Остановить'
    tick = -> { pick(:dupes).status.text = Fmt.short(finder.stage, 150) }
    in_background(:dupes, -> { finder.run }, tick) do
      @du_btn.text = '🔎 Найти'
      raise finder.error if finder.error

      @du_groups = finder.groups
      pick_fill(:dupes, @du_groups.flatten(1).first(MAX_ROWS), finder.cancelled? ? 'Остановлено.' : dupes_summary)
    end
  end

  def dupes_mark_extra
    keep = (@du_groups || []).to_h { |g| [DupeFinder.keeper(g).path, true] }
    return say('Сначала нажмите «Найти».') if keep.empty?

    pick_mark(:dupes) { |i| !keep[i.path] }
  end

  # Группы, в которых отмечены все файлы
  def dupes_without_copy(sel)
    paths = sel.to_h { |i| [i.path, true] }
    @du_groups.select { |g| g.all? { |i| paths[i.path] } }
  end

  # Есть ли у файла неотмеченная копия, которая до сих пор на месте и не менялась
  def dupes_copy_left?(item, sel)
    paths = (@du_sel_cache&.first.equal?(sel) ? @du_sel_cache : (@du_sel_cache = [sel, sel.to_h { |i| [i.path, true] }])).last
    group = @du_groups.find { |g| g.any? { |i| i.path == item.path } }
    group&.any? { |i| !paths[i.path] && UserFiles.same?(i) }
  end
end
