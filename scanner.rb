# frozen_string_literal: true
# Мусорщик — что занимает место на диске (кольцевая диаграмма + таблица, удаление в Корзину)
# и удаление программ с поиском остатков (вкладка «Программы»). Ruby + glimmer-dsl-libui + WinAPI через Fiddle.

require 'rbconfig'
# Имя главного файла Ruby отдаёт в кодировке консоли, и русские буквы в пути превращаются в «????».
# Путь самого Ruby приходит целым, поэтому в собранной программе (Ruby лежит рядом) считаем от него.
packed = File.join(RbConfig::TOPDIR, 'src')
APP_DIR = File.exist?(File.join(packed, 'scanner.rb')) ? packed : File.dirname(File.expand_path(__FILE__))
Dir.chdir(ENV['USERPROFILE']) rescue nil # не держать папку программы: её может понадобиться удалить или обновить

# Режим помощника: запущен с правами администратора только чтобы удалить остатки, без окна
if (job_i = ARGV.index('--cleanup'))
  require File.join(APP_DIR, 'lib/programs')
  Programs.run_cleanup_job(ARGV[job_i + 1].to_s.delete('"'))
  exit!(0)
end

require File.join(APP_DIR, 'lib/win32') # до libui: учит Fiddle открывать dll по пути с русскими буквами
require 'glimmer-dsl-libui'

# Пока открыто сообщение (MessageBox), таймеры libui продолжают тикать. Если сообщение открыл сам таймер,
# он открывал бы его снова и снова. Поэтому следующий тик ждёт, пока закончится предыдущий.
module TimerNoReentry
  def timer(seconds = 0.1, repeat: true, &block)
    busy = false
    super(seconds, repeat: repeat) do
      next true if busy # true — не останавливать таймер: libui освободила бы его дважды

      busy = true
      begin
        block.call
      ensure
        busy = false
      end
    end
  end
end
Glimmer::LibUI.singleton_class.prepend(TimerNoReentry)
require File.join(APP_DIR, 'lib/fs_tree')
require File.join(APP_DIR, 'lib/mft')
require File.join(APP_DIR, 'lib/programs_tab')
require File.join(APP_DIR, 'lib/startup_tab')
require File.join(APP_DIR, 'lib/cleaner_tab')
require File.join(APP_DIR, 'lib/files_tabs')
require File.join(APP_DIR, 'lib/updater')
require File.join(APP_DIR, 'lib/theme')
require File.join(APP_DIR, 'lib/plural')

module Fmt
  UNITS = %w[Б КБ МБ ГБ ТБ].freeze

  def self.size(bytes)
    return '—' if bytes.nil?

    v = bytes.to_f
    i = 0
    while v >= 1024 && i < UNITS.size - 1
      v /= 1024
      i += 1
    end
    i.zero? ? "#{bytes} Б" : format(v >= 100 ? '%.0f %s' : '%.1f %s', v, UNITS[i]).tr('.', ',')
  end

  def self.count(n)
    n.to_s.reverse.scan(/\d{1,3}/).join(' ').reverse
  end

  def self.files(n) = "#{count(n)} #{Plural.pick(n, 'файл', 'файла', 'файлов')}"
  def self.dirs(n) = "#{count(n)} #{Plural.pick(n, 'папка', 'папки', 'папок')}"

  # длинный путь -> «начало…конец», чтобы метки не раздували окно
  def self.short(text, max = 95)
    s = text.to_s
    return s if s.size <= max

    head = max * 2 / 5
    "#{s[0, head]}…#{s[-(max - head - 1)..]}"
  end

  def self.pct(part, whole)
    return '' if whole.nil? || whole <= 0

    format('%.1f%%', part * 100.0 / whole).tr('.', ',')
  end
end

module Palette
  EXT = {
    video: %w[mp4 mkv avi mov wmv m4v webm ts flv mpg mpeg vob m2ts 3gp],
    audio: %w[mp3 flac wav m4a ogg aac wma opus ape],
    image: %w[jpg jpeg png gif bmp webp heic tif tiff psd raw cr2 nef svg ico],
    archive: %w[zip rar 7z tar gz bz2 xz iso img cab vhd vhdx wim esd dmg zst],
    program: %w[exe dll sys msi msix appx so ocx drv node pak],
    document: %w[pdf doc docx xls xlsx ppt pptx txt rtf odt csv md epub djvu],
    data: %w[mdf ldf bak db sqlite log dat edb pst ost vmdk qcow2 bin]
  }.freeze
  KIND = EXT.each_with_object({}) { |(k, list), h| list.each { |e| h[e] = k } }.freeze
  COLORS = {
    video: [155, 89, 182], audio: [230, 126, 34], image: [241, 196, 15],
    archive: [231, 76, 60], program: [52, 152, 219], document: [26, 188, 156],
    data: [127, 140, 141], other: [170, 170, 170], small: [214, 214, 214]
  }.freeze
  NAMES = {
    video: 'видео', audio: 'музыка', image: 'картинки', archive: 'архивы/образы',
    program: 'программы', document: 'документы', data: 'базы/логи/диски ВМ', other: 'прочее'
  }.freeze

  def self.kind(node)
    return :small if node.virtual

    ext = File.extname(node.name).delete('.').downcase
    KIND[ext] || :other
  end

  def self.hsl(h, s, l)
    q = l < 0.5 ? l * (1 + s) : l + s - l * s
    p = 2 * l - q
    [h + 1.0 / 3, h, h - 1.0 / 3].map do |t|
      t += 1 if t.negative?
      t -= 1 if t > 1
      c = if t < 1.0 / 6 then p + (q - p) * 6 * t
          elsif t < 0.5 then q
          elsif t < 2.0 / 3 then p + (q - p) * (2.0 / 3 - t) * 6
          else p
          end
      (c * 255).round
    end
  end

  def self.dir_color(hue, depth)
    hsl(hue, 0.55, [0.40 + depth * 0.07, 0.85].min)
  end
end

class ScannerApp
  include Glimmer
  include ProgramsTab
  include StartupTab
  include CleanerTab
  include FilesTabs
  include Sorting

  # Вкладки по порядку: ключ, заголовок, нужны ли права администратора. Содержимое, кроме «Диска»,
  # строится при первом открытии, поэтому окно появляется быстрее.
  TABS = [
    [:disk, '💽 Диск', false], [:growth, '📈 Что выросло', false], [:advice, '💡 Что удалить', false],
    [:dupes, '👯 Дубликаты', false], [:programs, '📦 Программы', true], [:startup, '🚀 Автозагрузка', true],
    [:cleaner, '🧹 Очистка', true]
  ].freeze

  MAX_DEPTH = 6
  MIN_SWEEP = 0.0035 # рад: тоньше не рисуем
  TAU = Math::PI * 2
  Seg = Struct.new(:node, :depth, :a0, :a1, :r0, :r1, :rgb)

  def initialize
    @drives = Win32.drives
    @admin = Win32.admin?
    @root = nil
    @view = nil
    @selected = nil
    @hover = nil
    @segs = []
    @layout_key = nil
    @scanner = nil
    @table_nodes = []
    @table_mode = 0
    @brush = ::LibUI::FFI::DrawBrush.malloc(Fiddle::RUBY_FREE)
    @stroke = ::LibUI::FFI::DrawStrokeParams.malloc(Fiddle::RUBY_FREE)
    @stroke.Cap = 0
    @stroke.Join = 0
    @stroke.MiterLimit = 10
    @stroke.Dashes = nil
    @stroke.NumDashes = 0
    @stroke.DashPhase = 0
  end

  def drive_label(d)
    name = d[:label].to_s.empty? ? d[:type] : "#{d[:label]}, #{d[:type].downcase}"
    "#{d[:root][0, 2]}  #{name} — #{Fmt.size(d[:total])}, свободно #{Fmt.size(d[:free])}"
  end

  # ---------------- окно ----------------
  def launch
    Win32.set_app_id('Musorshchik.DiskCleaner')
    @window = window('Мусорщик', 1280, 800) {
      margined true

      tab {
      tab_item('💽 Диск') {
      vertical_box {
        horizontal_box {
          stretchy false
          @drive_combo = combobox {
            items(@drives.map { |d| drive_label(d) })
            selected 0 unless @drives.empty?
          }
          button('Папка…') {
            stretchy false
            on_clicked { choose_folder }
          }
          @scan_btn = button('Сканировать') {
            stretchy false
            on_clicked { @scanner && !@scanner.done? ? @scanner.cancel! : start_scan(selected_drive_root) }
          }
          @up_btn = button('⬆ Вверх') {
            stretchy false
            on_clicked { go_up }
          }
          @theme_btn = button(Theme.dark? ? '☀ Светлая' : '🌙 Тёмная') {
            stretchy false
            on_clicked { toggle_theme }
          }
          @upd_btn = button('⟳ Обновления') {
            stretchy false
            on_clicked { update_clicked }
          }
          unless @admin
            button('⚡ Быстро (от администратора)') {
              stretchy false
              on_clicked { relaunch_as_admin }
            }
          end
        }

        @status = label('Выберите диск или папку и нажмите «Сканировать».') { stretchy false }

        horizontal_box {
          @area = area {
            on_draw { |p| draw(p) }
            on_mouse_event { |e| mouse(e) }
            on_key_down do |k|
              if k[:key_value] == 8 || k[:ext_key] == :escape
                go_up
                true
              else
                false
              end
            end
          }

          vertical_box {
            @mode_combo = combobox {
              stretchy false
              items ['Содержимое текущей папки', 'Самые большие файлы внутри (топ-100)']
              selected 0
              on_selected { |c| @table_mode = c.selected; refresh_table }
            }
            @table = table {
              ['Имя', 'Размер', '% от папки', 'Файлов'].each_with_index do |t, i|
                text_column(t) { on_clicked { sort_toggle(:disk, @table, i, i.positive?); refresh_table } }
              end
              cell_rows []
              sortable false # строки связаны с @table_nodes по номеру
              selection_mode :zero_or_one
              on_selection_changed { |_t, sel, _a, _r| table_selected(sel) }
              on_row_double_clicked { |_t, row| table_open(row) }
            }
            @sel_label = label('Ничего не выбрано') { stretchy false }
            horizontal_box {
              stretchy false
              button('Открыть в Проводнике') { on_clicked { open_selected } }
              button('Удалить в Корзину') { on_clicked { delete_selected } }
            }
          }
        }

        @hover_label = label(legend_text) { stretchy false }
      }
      }
      @tab_items = TABS.drop(1).to_h { |key, title, _| [key, tab_item(title)] }
      }

      on_closing do
        @scanner&.cancel!
        nil
      end
    }
    # scanner.exe "D:\Папка" — сразу сканировать эту папку
    if !defined?(Ocran) && (auto = ARGV.each_with_index.find { |a, i| !a.start_with?('-') && ARGV[i - 1] != '--tab' || (i.zero? && !a.start_with?('-')) }&.first)
      Glimmer::LibUI.timer(0.3, repeat: false) do
        start_scan(auto.delete('"').strip) # "D:\" в командной строке приходит как D:"
        false
      end
    end
    set_window_icon
    start_nav_poll unless defined?(Ocran)
    start_tab_watch unless defined?(Ocran)
    start_update_check unless defined?(Ocran)
    fit_columns(:disk) unless defined?(Ocran)
    @window.show unless defined?(Ocran) # при сборке exe окно строим, но не показываем
  end

  # ---------------- вкладки ----------------
  def tab_ready?(key) = key == :disk || (@tabs_built ||= {})[key]

  def build_tab(key)
    return if key.nil? || tab_ready?(key)

    @tabs_built[key] = true
    @tab_items[key].root_proxy.content { send(:"#{key}_tab") }
    send(:"init_#{key}")
    fit_columns(key)
    Theme.apply(main_hwnd) if Theme.dark?
  end

  # Столбцы таблиц: по умолчанию они узкие, и пути не видно. Ширину ставим, когда таблица уже получила размер.
  COLUMNS = {
    disk: { :@table => [0.5, 0.17, 0.17, 0.14] },
    growth: { :@gr_table => [0.6, 0.12, 0.14, 0.13] },
    programs: { :@prog_table => [0.32, 0.17, 0.15, 0.13, 0.155, 0.05], :@left_table => [0.06, 0.4, 0.11, 0.1, 0.16, 0.16] },
    startup: { :@st_table => [0.05, 0.22, 0.15, 0.2, 0.37] },
    cleaner: { :@cl_table => [0.04, 0.27, 0.09, 0.08, 0.51] },
    advice: [0.04, 0.27, 0.08, 0.26, 0.08, 0.26], dupes: [0.04, 0.06, 0.3, 0.08, 0.08, 0.43]
  }.freeze

  def fit_columns(key)
    spec = COLUMNS[key]
    list = spec.is_a?(Array) ? [[pick(key).table, spec]] : spec.map { |iv, parts| [instance_variable_get(iv), parts] }
    tries = 0
    Glimmer::LibUI.timer(0.1) do
      list.reject! { |tbl, parts| Win32.column_widths(::LibUI.control_handle(tbl.libui), parts) }
      (tries += 1) > 30 || list.empty? ? false : nil
    end
  end

  def select_tab(key)
    Win32.click_tab(@tab_hwnd, TABS.index { |k, _, _| k == key }) if @tab_hwnd
  end

  # Следим, какая вкладка открыта: строим её при первом открытии. Программам, автозагрузке и очистке
  # нужны права администратора: без них перезапуск через окно UAC сразу на этой вкладке.
  # Если в UAC отказались, остаёмся как есть и больше не спрашиваем.
  def start_tab_watch
    @tab_hwnd = Win32.find_child(main_hwnd, 'SysTabControl32') or return
    if (i = ARGV.index('--tab'))
      Win32.click_tab(@tab_hwnd, ARGV[i + 1].to_i)
    end
    asked = false
    Glimmer::LibUI.timer(0.1) do
      cur = Win32.tab_index(@tab_hwnd)
      key, _title, admin = TABS[cur]
      if admin && !@admin && !asked
        asked = true
        relaunch_admin_tab(cur)
      end
      build_tab(key)
      nil
    end
  end

  # ---------------- обновление ----------------
  # Раз в сутки тихо смотрим номер последней версии на GitHub; ничего не ставим без нажатия кнопки
  def start_update_check
    return unless Updater.due?

    th = Thread.new { Updater.latest }
    th.report_on_exception = false
    Glimmer::LibUI.timer(1) do
      next nil if th.alive?

      rel = (th.value rescue nil)
      Updater.checked! if rel
      @upd_btn.text = "⬆ Обновить до #{rel.version}" if rel && Updater.newer?(rel.version)
      false
    end
  end

  def update_wait(text, work)
    @upd_btn.enabled = false
    old = @status.text
    @status.text = text
    th = Thread.new { work.call }
    th.report_on_exception = false
    Glimmer::LibUI.timer(0.3) do
      next nil if th.alive?

      @upd_btn.enabled = true
      @status.text = old
      begin
        yield th.value
      rescue StandardError => e
        Win32.info("Обновление не вышло: #{e.message}", 'Мусорщик')
      end
      false
    end
  end

  def update_clicked
    update_wait('Проверяю обновления…', -> { Updater.latest }) do |rel|
      Updater.checked!
      next Win32.info("У вас последняя версия: #{Musor::VERSION}.", 'Мусорщик') unless Updater.newer?(rel.version)

      dir = Updater.install_dir
      unless dir
        Win32.shell_open("#{Musor::REPO}/releases/latest")
        next
      end
      next unless Win32.confirm("Есть версия #{rel.version}, у вас #{Musor::VERSION}.\n\nСкачать и установить? Программа закроется и откроется снова.", 'Обновление')

      update_wait("Скачиваю версию #{rel.version}…", -> { Updater.fetch(rel) }) do |setup|
        raise 'Windows не запустила установщик' unless Updater.install(setup, dir)

        @scanner&.cancel!
        ::LibUI.quit
        exit!(0)
      end
    end
  end

  # Иконка «солнышко» на окне и в панели задач (exe запускает rubyw.exe, у него своя иконка)
  def set_window_icon
    ico = File.join(APP_DIR, 'scanner.ico')
    return unless File.exist?(ico)

    hwnd = ::LibUI.control_handle(@window.libui)
    Win32.set_window_icon(hwnd, ico)
    Glimmer::LibUI.timer(0.05, repeat: false) { Theme.apply(hwnd) if Theme.dark?; false } unless defined?(Ocran)
    exe = Win32.self_exe
    Win32.set_window_appmodel(hwnd, app_id: 'Musorshchik.DiskCleaner',
                                    icon: exe ? "#{exe},0" : ico,
                                    command: exe ? %("#{exe}") : %("#{RbConfig.ruby.sub(/ruby\.exe\z/i, 'rubyw.exe')}" "#{File.join(APP_DIR, 'scanner.rb')}"),
                                    name: 'Мусорщик')
  rescue StandardError => e
    warn e.message
  end

  def mode_hint
    return '' unless @scan_path.to_s =~ /\A[A-Za-z]:\\?\z/

    @admin ? '' : '  — быстрее: кнопка «⚡ Быстро»'
  end

  # Перезапуск себя с правами администратора (UAC) и сразу сканирование выбранного диска
  def relaunch_as_admin
    target = @scan_path || selected_drive_root
    exe = Win32.self_exe
    if exe
      ok = Win32.run_as_admin(exe, %("#{target.chomp('\\')}"), main_hwnd)
    else
      rubyw = File.join(RbConfig::CONFIG['bindir'], 'rubyw.exe')
      ok = Win32.run_as_admin(rubyw, %("#{File.join(APP_DIR, 'scanner.rb')}" "#{target.chomp('\\')}"), main_hwnd)
    end
    if ok
      @scanner&.cancel!
      ::LibUI.quit
      exit!(0)
    end
    Win32.info("Быстрый режим не запущен: #{Win32.runas_reason}

Нажмите ⚡ ещё раз и в окне Windows выберите «Да».", 'Мусорщик')
  rescue StandardError => e
    Win32.info("Не удалось перезапуститься с правами:
#{e.message}", 'Мусорщик')
  end

  def main_hwnd = ::LibUI.control_handle(@window.libui)

  def legend_text
    'Клик по папке — внутрь. Назад/вперёд — боковые кнопки мыши, Alt+←/→, клик по центру, «..». Правый клик — выбрать.'
  end

  def selected_drive_root
    i = @drive_combo.selected
    i && i >= 0 && @drives[i] ? @drives[i][:root] : 'C:\\'
  end

  def choose_folder
    return unless ::LibUI.respond_to?(:open_folder)

    ptr = ::LibUI.open_folder(@window.libui)
    return if ptr.nil? || ptr.null?

    path = ptr.to_s.force_encoding(Encoding::UTF_8)
    ::LibUI.free_text(ptr)
    start_scan(path.tr('/', '\\')) unless path.empty?
  end

  # ---------------- сканирование ----------------
  def start_scan(path, force_slow: false)
    @scan_path = path
    @scan_error = nil
    fast = !force_slow && MftScanner.available?(path)
    @scanner = fast ? MftScanner.new(path) : FsScanner.new(path)
    @fast_mode = fast
    @scan_btn.text = 'Остановить'
    @status.text = "Сканирую #{path}…"
    sc = @scanner
    Thread.new do
      sc.run
    rescue StandardError => e
      @scan_error = e.message
      warn e.full_message
    end
    Glimmer::LibUI.timer(0.3) do
      next false unless sc.equal?(@scanner)

      if sc.done?
        finish_scan(sc)
        false
      else
        cur = sc.current.to_s
        cur = "…#{cur[-70..]}" if cur.size > 72
        @status.text = Fmt.short("Сканирую: #{Fmt.files(sc.files_count)}, #{Fmt.size(sc.bytes)}  —  #{cur}", 150)
        nil
      end
    end
  end

  def finish_scan(sc)
    @scan_btn.text = 'Сканировать'
    if @scan_error && sc.is_a?(MftScanner) && !sc.cancelled?
      # быстрый режим не вышел (например, том занят) — обычный обход
      return start_scan(@scan_path, force_slow: true)
    end
    @root = sc.root
    files_tabs_reset
    @kind_filter = nil
    @selected = nil
    @hover = nil
    @forward = []
    @kind_cache = nil
    set_view(@root)
    grown = sc.cancelled? ? '' : growth_after_scan(@root, sc.is_a?(MftScanner))
    note = sc.cancelled? ? ' (остановлено, данные неполные)' : ''
    err = sc.errors.positive? ? ", нет доступа к #{Fmt.count(sc.errors)} #{Plural.pick(sc.errors, 'папке', 'папкам', 'папкам')}" : ''
    @status.text = "#{@root.path}: #{Fmt.size(@root.size)}, #{Fmt.files(@root.files)}, " \
                   "#{Fmt.dirs(@root.dirs)}, #{format('%.1f', sc.elapsed || 0).tr('.', ',')} с#{err}#{note}#{grown}" +
                   (sc.is_a?(MftScanner) ? '  ⚡ быстрый режим (MFT)' : mode_hint)
  end

  # ---------------- навигация ----------------
  def set_view(node)
    @view = node
    @layout_key = nil
    @hover = nil
    show_hover(nil)
    refresh_table
    @area.queue_redraw_all
  end

  def go_up
    return unless @view&.parent

    (@forward ||= []).push(@view)
    set_view(@view.parent)
  end

  # «Вперёд» — обратно в папку, из которой поднялись
  def go_forward
    n = (@forward ||= []).pop
    set_view(n) if n && @view && !n.equal?(@view) && @view.ancestor_of?(n)
  end

  def navigate_into(node)
    @forward = []
    set_view(node)
  end

  # Боковые кнопки мыши (назад/вперёд) и Alt+стрелки: опрос состояния, пока окно активно —
  # работает, где бы ни был курсор (над диаграммой, таблицей, кнопками).
  def start_nav_poll
    hwnd = ::LibUI.control_handle(@window.libui)
    prev = {}
    Glimmer::LibUI.timer(0.04) do
      if Win32.foreground?(hwnd) && @view
        alt = Win32.key_down?(0x12)
        { back: Win32.key_down?(0x05) || (alt && Win32.key_down?(0x25)),
          fwd: Win32.key_down?(0x06) || (alt && Win32.key_down?(0x27)) }.each do |k, down|
          if down && !prev[k]
            k == :back ? go_up : go_forward
          end
          prev[k] = down
        end
      else
        prev.clear
      end
      nil
    end
  rescue StandardError => e
    warn e.message
  end

  # ---------------- раскладка и отрисовка ----------------
  def layout(w, h)
    key = [@view.object_id, @view.size, w.round, h.round, @kind_filter]
    return if key == @layout_key

    @layout_key = key
    @segs = []
    @cx = w / 2.0
    @cy = h / 2.0
    big_r = [w, h].min / 2.0 - 6
    @rc = big_r * 0.2
    @ring = (big_r - @rc) / MAX_DEPTH
    place(@view, 1, 0.0, TAU, 0.0)
  end

  # Папка красится цветом того типа файлов, которого в ней больше всего по объёму;
  # чем глубже кольцо — тем светлее. Смешанная папка (нет явного лидера) — приглушённая.
  def dir_rgb(node, depth)
    sizes = kind_sizes(node)
    total = sizes.values.sum
    return [200, 200, 200] if total <= 0

    kind, bytes = sizes.max_by { |_k, v| v }
    base = Palette::COLORS[kind]
    share = bytes.to_f / total
    gray = share < 0.5 ? 0.45 : 0.0
    light = [0.08 + depth * 0.07, 0.55].min
    base.map do |v|
      v = v * (1 - gray) + 170 * gray
      (v + (255 - v) * light).round
    end
  end

  # Объём по типам файлов внутри папки (считается один раз на папку, кэшируется)
  def kind_sizes(node)
    @kind_cache ||= {}.compare_by_identity
    cached = @kind_cache[node]
    return cached if cached

    acc = Hash.new(0)
    # обход без рекурсии; вложенные папки берём из кэша, если уже посчитаны
    stack = [node]
    until stack.empty?
      n = stack.pop
      n.children.each do |ch|
        if ch.dir?
          if (sub = @kind_cache[ch])
            sub.each { |k, v| acc[k] += v }
          else
            stack << ch
          end
        else
          acc[Palette.kind(ch)] += ch.size
        end
      end
    end
    @kind_cache[node] = acc
  end

  # Размер узла с учётом фильтра по категории (клик по легенде): только байты этой категории
  def fsize(n)
    return n.size unless @kind_filter

    n.dir? ? kind_sizes(n)[@kind_filter] : (Palette.kind(n) == @kind_filter ? n.size : 0)
  end

  def kids(node)
    return node.children unless @kind_filter

    node.children.map { |c| [c, fsize(c)] }.reject { |_c, s| s <= 0 }.sort_by { |_c, s| -s }.map(&:first)
  end

  def place(node, depth, a0, a1, hue)
    total = fsize(node).to_f
    return if total <= 0

    a = a0
    kids(node).each do |c|
      sw = (a1 - a0) * fsize(c) / total
      break if sw < MIN_SWEEP

      hh = depth == 1 ? (a + sw / 2) / TAU : hue
      rgb = if @kind_filter && c.dir?
              base = Palette::COLORS[@kind_filter]
              light = [0.08 + depth * 0.07, 0.55].min
              base.map { |v| (v + (255 - v) * light).round }
            else
              c.dir? ? dir_rgb(c, depth) : Palette::COLORS[Palette.kind(c)]
            end
      @segs << Seg.new(c, depth, a, a + sw, @rc + (depth - 1) * @ring, @rc + depth * @ring, rgb)
      place(c, depth + 1, a, a + sw, hh) if c.dir? && depth < MAX_DEPTH && !c.children.empty?
      a += sw
    end
  end

  def set_brush(rgb, alpha = 1.0)
    @brush.Type = 0
    @brush.R = rgb[0] / 255.0
    @brush.G = rgb[1] / 255.0
    @brush.B = rgb[2] / 255.0
    @brush.A = alpha
  end

  # Цвета диаграммы для светлой и тёмной темы
  PAL = {
    light: { bg: [255, 255, 255], stroke: [255, 255, 255], text: [70, 70, 70], dim: [160, 160, 160], sel: [20, 20, 20],
             center: [206, 176, 216], center_hover: [222, 196, 230], center_text: [40, 30, 50], center_sub: [80, 60, 90],
             center_line: [90, 70, 100], legend_on: [225, 235, 250], link: [40, 90, 160], hint: [90, 90, 90] },
    dark: { bg: [32, 32, 32], stroke: [32, 32, 32], text: [225, 225, 225], dim: [115, 115, 115], sel: [245, 245, 245],
            center: [88, 66, 102], center_hover: [110, 86, 126], center_text: [245, 240, 250], center_sub: [205, 195, 215],
            center_line: [150, 125, 165], legend_on: [45, 60, 85], link: [120, 170, 240], hint: [180, 180, 180] }
  }.freeze

  def pal(k) = PAL[Theme.dark? ? :dark : :light][k]

  def rgbh(k)
    r, g, b = pal(k)
    { r: r, g: g, b: b }
  end

  def toggle_theme
    Theme.save(!Theme.dark?)
    @theme_btn.text = Theme.dark? ? '☀ Светлая' : '🌙 Тёмная'
    Theme.apply(::LibUI.control_handle(@window.libui))
    @area.queue_redraw_all
  end

  def fill_path(ctx, rgb, stroke_rgb: :default, thickness: 0.7)
    stroke_rgb = pal(:stroke) if stroke_rgb == :default
    path =::LibUI.draw_new_path(0)
    yield path
    ::LibUI.draw_path_end(path)
    set_brush(rgb)
    ::LibUI.draw_fill(ctx, path, @brush)
    if stroke_rgb
      set_brush(stroke_rgb)
      @stroke.Thickness = thickness
      ::LibUI.draw_stroke(ctx, path, @brush, @stroke)
    end
    ::LibUI.draw_free_path(path)
  end

  # Кольцевой сектор как многоугольник: внешняя дуга по часовой, внутренняя обратно.
  # (дуги libui с флагом negative на Windows рисуются непредсказуемо)
  def sector(path, s)
    st = s.a0 - Math::PI / 2
    sw = s.a1 - s.a0
    n = (sw * s.r1 / 3.0).ceil.clamp(1, 360)
    step = sw / n
    first = true
    (0..n).each do |i|
      a = st + step * i
      x = @cx + s.r1 * Math.cos(a)
      y = @cy + s.r1 * Math.sin(a)
      if first
        ::LibUI.draw_path_new_figure(path, x, y)
        first = false
      else
        ::LibUI.draw_path_line_to(path, x, y)
      end
    end
    n.downto(0) do |i|
      a = st + step * i
      ::LibUI.draw_path_line_to(path, @cx + s.r0 * Math.cos(a), @cy + s.r0 * Math.sin(a))
    end
    ::LibUI.draw_path_close_figure(path)
  end

  def draw(p)
    ctx = p[:context]
    w = p[:area_width]
    h = p[:area_height]
    fill_path(ctx, pal(:bg), stroke_rgb: nil) { |pa| ::LibUI.draw_path_add_rectangle(pa, 0, 0, w, h) }
    return draw_hint(w, h) unless @view

    layout(w, h)
    @segs.each do |s|
      rgb = s.rgb
      rgb = rgb.map { |c| [c + 45, 255].min } if @hover.equal?(s)
      fill_path(ctx, rgb) { |pa| sector(pa, s) }
    end
    if @selected
      s = @segs.find { |x| x.node.equal?(@selected) }
      fill_path(ctx, s.rgb, stroke_rgb: pal(:sel), thickness: 2.5) { |pa| sector(pa, s) } if s
    end
    center_rgb = @hover == :center ? pal(:center_hover) : pal(:center)
    fill_path(ctx, center_rgb, stroke_rgb: pal(:center_line), thickness: 1) do |pa|
      ::LibUI.draw_path_new_figure_with_arc(pa, @cx, @cy, @rc, 0, TAU, 0)
      ::LibUI.draw_path_close_figure(pa)
    end
    draw_center_text
    draw_legend(ctx, h)
  end

  LEGEND_ITEMS = (Palette::NAMES.to_a + [[:small, 'мелкие файлы']]).freeze

  def draw_legend(ctx, h)
    y0 = h - LEGEND_ITEMS.size * 16 - 6
    @legend_rows = []
    if @kind_filter
      text(8, y0 - 18, 200) { string('✕ показать всё') { font family: 'Segoe UI', size: 8, weight: :bold; color(**rgbh(:link)) } }
      @legend_rows << [:all, y0 - 18, y0 - 2]
    end
    LEGEND_ITEMS.each_with_index do |(k, n), i|
      y = y0 + i * 16
      on = @kind_filter == k
      if on
        fill_path(ctx, pal(:legend_on), stroke_rgb: [90, 130, 200], thickness: 1) { |pa| ::LibUI.draw_path_add_rectangle(pa, 4, y, 176, 15) }
      end
      fill_path(ctx, Palette::COLORS[k], stroke_rgb: [120, 120, 120], thickness: 0.5) { |pa| ::LibUI.draw_path_add_rectangle(pa, 8, y + 2, 11, 11) }
      dim = @kind_filter && !on
      bytes = @view ? kind_sizes(@view)[k] : 0
      label = bytes.positive? ? "#{n} — #{Fmt.size(bytes)}" : n
      text(24, y, 160) {
        string(label) {
          font family: 'Segoe UI', size: 8, weight: (on ? :bold : :normal)
          color(**rgbh(dim ? :dim : :text))
        }
      }
      @legend_rows << [k, y, y + 16]
    end
  end

  def legend_hit(x, y)
    return nil unless @legend_rows && x >= 4 && x <= 184

    row = @legend_rows.find { |_k, ya, yb| y >= ya && y < yb }
    # один и тот же объект на категорию: клик засчитывается по equal? между нажатием и отпусканием
    row && (@legend_targets ||= Hash.new { |hh, k| hh[k] = [:legend, k].freeze })[row[0]]
  end

  def set_kind_filter(k)
    @kind_filter = (k == :all || @kind_filter == k) ? nil : k
    @selected = nil if @selected && @kind_filter && fsize(@selected).zero?
    refresh_table
    @area.queue_redraw_all
    @hover_label.text = if @kind_filter
                          "Показано только: #{LEGEND_ITEMS.to_h[@kind_filter]} — #{Fmt.size(fsize(@view))}. " \
                            'Клик по ней ещё раз или «✕ показать всё» — вернуть всё.'
                        else
                          legend_text
                        end
  end

  def draw_center_text
    name = @view.parent ? @view.name : (@view.path.split('\\').reject(&:empty?).last || @view.path)
    name += '\\' if name =~ /\A[A-Za-z]:\z/
    name = "#{name[0, 22]}…" if name.size > 23
    width = @rc * 1.8
    text(@cx - width / 2, @cy - 34, width) {
      align :center
      string("#{name}\n") { font family: 'Segoe UI', size: 10; color(**rgbh(:center_text)) }
      string("#{Fmt.size(fsize(@view))}\n") { font family: 'Segoe UI', size: 16, weight: :bold; color(**rgbh(:center_text)) }
      sub = if @view.parent then '⬆ назад' elsif @kind_filter then "только: #{LEGEND_ITEMS.to_h[@kind_filter]}" else "#{Fmt.files(@view.files)}" end
      string(sub) { font family: 'Segoe UI', size: 9; color(**rgbh(:center_sub)) }
    }
  end

  def draw_hint(w, _h)
    text(20, 20, w - 40) {
      string("Выберите диск в списке сверху и нажмите «Сканировать»,\nили «Папка…», чтобы просканировать одну папку.") {
        font family: 'Segoe UI', size: 12
        color(**rgbh(:hint))
      }
    }
  end

  # ---------------- мышь ----------------
  def hit(x, y)
    return nil unless @view && @cx
    if (lg = legend_hit(x, y))
      return lg
    end

    dx = x - @cx
    dy = y - @cy
    r = Math.hypot(dx, dy)
    return :center if r < @rc

    a = (Math.atan2(dy, dx) + Math::PI / 2) % TAU
    @segs.find { |s| r >= s.r0 && r < s.r1 && a >= s.a0 && a < s.a1 }
  end

  def mouse(e)
    target = hit(e[:x], e[:y])
    if e[:down].positive?
      @press = [e[:down], target] # клик засчитываем на отпускании над тем же местом
    elsif e[:up].positive?
      btn, t0 = @press
      @press = nil
      click(target, btn, e[:count]) if btn == e[:up] && t0.equal?(target)
    elsif e[:held].zero? && !target.equal?(@hover)
      @hover = target
      show_hover(target)
      @area.queue_redraw_all
    end
  end

  def click(target, button, _count)
    return if target.nil?

    if target == :center
      go_up if button == 1
      return
    end
    if target.is_a?(Array) && target[0] == :legend
      set_kind_filter(target[1]) if button == 1
      return
    end
    node = target.node
    if button == 1 && node.dir? && !node.children.empty?
      navigate_into(node)
    else
      select_node(node)
    end
  end

  def show_hover(t)
    @hover_label.text = Fmt.short(hover_text(t), 150)
  end

  def hover_text(t)
      case t
      when nil then legend_text
      when :center then @view.parent ? "Назад: #{@view.parent.path}" : @view.path
      when Array
        t[1] == :all ? 'Показать все типы файлов' : "Клик — показать только «#{LEGEND_ITEMS.to_h[t[1]]}»"
      else
        n = t.node
        kind = n.dir? ? "папка, #{Fmt.files(n.files)}" : Palette::NAMES[Palette.kind(n)] || 'мелкие файлы'
        "#{n.virtual ? "#{n.parent.path}\\#{n.name}" : n.path}  —  #{Fmt.size(n.size)} " \
          "(#{Fmt.pct(n.size, @view.size)} от текущей), #{kind}"
      end
  end

  # ---------------- таблица ----------------
  def refresh_table
    return unless @table

    @table_nodes = if @view.nil?
                     []
                   elsif @table_mode == 1
                     top_files(@view, 100)
                   else
                     kids(@view).first(500)
                   end
    if (col, desc = sort_state(:disk))
      by = [->(n) { n.name.downcase }, ->(n) { fsize(n) }, ->(n) { fsize(n) }, ->(n) { n.dir? ? n.files : nil }][col]
      @table_nodes = @table_nodes.values_at(*Sorting.order(@table_nodes, desc, &by))
    end
    @table_nodes = [:up] + @table_nodes if @view&.parent
    base = @view ? fsize(@view).to_i : 0
    @table_refreshing = true
    begin
      @table.selection = []
    rescue StandardError
      nil
    end
    @table.cell_rows = @table_nodes.map do |n|
      next ['⬆ ..  наверх', '', '', ''] if n == :up

      [(n.dir? ? '📁 ' : '') + n.name, Fmt.size(fsize(n)), Fmt.pct(fsize(n), base), n.dir? ? Fmt.count(n.files) : '']
    end
    # события выделения от замены строк приходят и после — снимаем флаг в следующем цикле
    Glimmer::LibUI.queue_main do
      begin
        @table.selection = [] # строка «..» после клика остаётся подсвеченной — снимаем
      rescue StandardError
        nil
      end
      @table_refreshing = false
    end
  end

  def top_files(root, limit)
    files = []
    stack = [root]
    until stack.empty?
      n = stack.pop
      n.children.each do |c|
        if c.dir?
          stack << c
        elsif !c.virtual && (!@kind_filter || Palette.kind(c) == @kind_filter)
          files << c
        end
      end
    end
    files.max_by(limit, &:size)
  end

  def table_selected(sel)
    return if @table_refreshing

    row = sel.is_a?(Array) ? sel.first : sel
    node = row && @table_nodes[row]
    if node == :up
      # даём таблице закончить обработку клика, иначе строка останется подсвеченной
      Glimmer::LibUI.timer(0.15, repeat: false) { go_up; false }
      return
    end

    select_node(node, from_table: true) if node
  end

  def table_open(row)
    node = @table_nodes[row]
    return unless node
    return go_up if node == :up

    node.dir? && !node.children.empty? ? navigate_into(node) : select_node(node)
  end

  # ---------------- выбор, Проводник, удаление ----------------
  def select_node(node, from_table: false)
    @selected = node
    @sel_label.text = Fmt.short(if node.virtual
                        "Выбрано: #{node.name} в #{node.parent.path} — их удалять по одному нельзя"
                      else
                        "Выбрано: #{node.path} — #{Fmt.size(node.size)}"
                      end, 90)
    if !from_table && (i = @table_nodes.index { |x| x.equal?(node) })
      @table.selection = i
    end
    @area.queue_redraw_all
  end

  def open_selected
    n = @selected || @view
    return unless n

    Win32.show_in_explorer(n.virtual ? n.parent.path : n.path)
  end

  PROTECTED = [
    /\A[A-Z]:\\?\z/i,
    /\A[A-Z]:\\Windows(\\|\z)/i,
    /\A[A-Z]:\\Program Files( \(x86\))?\z/i,
    /\A[A-Z]:\\ProgramData\z/i,
    /\A[A-Z]:\\Users(\\[^\\]+)?\z/i,
    /\\(pagefile|hiberfil|swapfile)\.sys\z/i
  ].freeze

  def delete_selected
    n = @selected
    if n.nil?
      Win32.info('Сначала выберите файл или папку: правый клик по диаграмме или строка в таблице.', 'Мусорщик')
      return
    end
    if n.virtual
      Win32.info('«Мелкие файлы» — это сводка по многим файлам, удалить её целиком нельзя. Откройте папку в Проводнике.', 'Мусорщик')
      return
    end
    path = n.path
    if PROTECTED.any? { |re| path.match?(re) }
      Win32.info("Это системный путь, удаление из программы запрещено:\n#{path}", 'Мусорщик')
      return
    end
    what = n.dir? ? "папку (#{Fmt.files(n.files)})" : 'файл'
    return unless Win32.confirm("Переместить в Корзину #{what}?\n\n#{path}\n\nРазмер: #{Fmt.size(n.size)}", 'Удаление в Корзину')

    ok = Win32.recycle(path)
    if ok && !File.exist?(path)
      parent = n.parent
      n.detach!
      @kind_cache = nil
      @selected = nil
      @sel_label.text = Fmt.short("Удалено в Корзину: #{path}", 90)
      set_view(@view.equal?(n) || n.ancestor_of?(@view) ? parent : @view)
    else
      Win32.info("Не удалось удалить (возможно, файл занят или нет прав):\n#{path}", 'Мусорщик')
    end
  end
end

# ошибку запуска покажет и сохранит Musorshchik.exe (tools\launcher.cs)
ScannerApp.new.launch
