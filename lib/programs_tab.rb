# frozen_string_literal: true
# Вкладка «Программы»: список установленных программ, удаление родным деинсталлятором,
# поиск и удаление остатков (папки — в Корзину, реестр — с резервной копией .reg).
require 'uri'
require_relative 'programs'
require_relative 'lockers'

module ProgramsTab
  SORT_KEYS = [
    ->(a) { a.name.downcase },
    ->(a) { a.publisher.downcase },
    ->(a) { a.version },
    ->(a) { a.size_kb.to_i },
    ->(a) { a.date.to_s },
    ->(a) { a.bits }
  ].freeze

  def programs_tab
    vertical_box {
      horizontal_box {
        stretchy false
        label('Поиск:') { stretchy false }
        @prog_search = entry {
          on_changed { refresh_programs_table }
        }
        button('Обновить список') {
          stretchy false
          on_clicked { load_programs }
        }
      }
      @prog_status = label('') { stretchy false }

      horizontal_box {
        vertical_box {
          @prog_table = table {
            %w[Название Издатель Версия Размер Установлена Бит].each_with_index do |t, i|
              text_column(t) { on_clicked { |_c, _i| sort_programs(i) } }
            end
            cell_rows []
            sortable false
            selection_mode :zero_or_one
            on_selection_changed { |_t, sel, _a, _r| program_selected(sel) }
          }
          @prog_info = label('Выберите программу.') { stretchy false }
          horizontal_box {
            stretchy false
            # не растягиваем: четыре одинаковые кнопки раздвигали окно шире экрана
            button('🗑 Удалить программу') { stretchy false; on_clicked { uninstall_program } }
            button('🔎 Поиск остатков') { stretchy false; on_clicked { search_leftovers } }
            button('Открыть папку') { stretchy false; on_clicked { open_program_dir } }
            button('В интернете') { stretchy false; on_clicked { web_search_program } }
          }
        }

        vertical_box {
          horizontal_box {
            stretchy false
            label('Уже удалена? Название:') { stretchy false }
            @left_name = entry
            button('🔎 Найти остатки') {
              stretchy false
              on_clicked { search_leftovers_by_name }
            }
          }
          @left_title = label('Остатки: выберите программу и нажмите «Поиск остатков».') { stretchy false }
          @left_table = table {
            checkbox_column('☑') {
              editable true
              on_clicked { check_all_leftovers(!(@left_rows || []).all?(&:first)) } # клик по заголовку — все/ничего
            }
            ['Путь', 'Размер', 'Что', 'Почему найдено', 'Что это'].each_with_index do |t, i|
              text_column(t) { on_clicked { sort_leftovers(i + 1) } }
            end
            cell_rows []
            sortable false
            selection_mode :zero_or_one
            on_selection_changed do |_t, sel, _a, _r|
              r = sel.is_a?(Array) ? sel.first : sel
              l = r && @leftovers[r]
              @left_path.text = l ? Fmt.short(l.path, 120) : ''
            end
          }
          # glimmer на Windows держит лишнюю пустую строку в конце; галочка в ней не должна ронять программу
          @left_table.define_singleton_method(:cell_row_for) { |row| super(row) || [false, '', '', '', '', ''] }
          @left_path = label('') { stretchy false }
          horizontal_box {
            stretchy false
            button('Отметить всё') { on_clicked { check_all_leftovers(true) } }
            button('Снять всё') { on_clicked { check_all_leftovers(false) } }
            button('Удалить отмеченное') { on_clicked { delete_leftovers } }
          }
          label("Папки и ярлыки — в Корзину. Ветки реестра — с копией .reg в\n#{backup_dir}") { stretchy false }
        }
      }
    }
  end

  def say(text) = Win32.info(text, 'Мусорщик')
  def ask(text) = Win32.confirm(text, 'Мусорщик')

  def backup_dir
    File.join(ENV['USERPROFILE'].to_s, 'Documents', 'Мусорщик - копии реестра').tr('/', '\\')
  end

  def relaunch_admin_tab(tab_i)
    exe = Win32.self_exe
    ok = if exe
           Win32.run_as_admin(exe, "--tab #{tab_i}", main_hwnd)
         else
           Win32.run_as_admin(File.join(RbConfig::CONFIG['bindir'], 'rubyw.exe'), %("#{File.expand_path('../scanner.rb', __dir__)}" --tab #{tab_i}), main_hwnd)
         end
    return unless ok

    @scanner&.cancel!
    ::LibUI.quit
    exit!(0)
  end

  def init_programs
    @apps = []
    @shown_apps = []
    @prog_sort = 0
    @prog_desc = false
    @leftovers = []
    @left_rows = []
    load_programs
  end

  def load_programs
    @apps = Programs.list
    refresh_programs_table
  rescue StandardError => e
    @prog_status.text = "Не удалось прочитать список программ: #{e.message}"
  end

  def sort_programs(col)
    @prog_desc = @prog_sort == col ? !@prog_desc : col == 3 # размер — сразу по убыванию
    @prog_sort = col
    sort_arrow(@prog_table, col, @prog_desc)
    refresh_programs_table
  end

  def refresh_programs_table
    q = @prog_search.text.to_s.strip.downcase
    list = q.empty? ? @apps : @apps.select { |a| "#{a.name} #{a.publisher}".downcase.include?(q) }
    list = list.sort_by(&SORT_KEYS[@prog_sort])
    list.reverse! if @prog_desc
    @shown_apps = list
    @prog_table.selection = []
    @prog_table.cell_rows = list.map do |a|
      [a.name, a.publisher, a.version, a.size_kb ? Fmt.size(a.size_kb.to_i * 1024) : '', a.install_date_text, a.bits]
    end
    total = @apps.sum { |a| a.size_kb.to_i } * 1024
    @prog_status.text = "Программ: #{@apps.size}#{q.empty? ? '' : ", найдено: #{list.size}"}, " \
                        "занимают (по данным установщиков) #{Fmt.size(total)}. Клик по заголовку — сортировка." +
                        (@admin ? '' : '  Без прав администратора часть остатков не удалить — запускайте «от администратора».')
    @cur_app = nil
  end

  def program_selected(sel)
    row = sel.is_a?(Array) ? sel.first : sel
    @cur_app = row && row >= 0 ? @shown_apps[row] : nil
    return @prog_info.text = 'Выберите программу.' unless @cur_app

    dir = Programs.install_dir(@cur_app)
    @prog_info.text = Fmt.short("#{@cur_app.name} — #{dir || 'папка установки неизвестна'}", 140)
  end

  def need_app
    sel = @prog_table.selection
    r = sel.is_a?(Array) ? sel.first : sel
    @cur_app = r && r >= 0 ? @shown_apps[r] : nil
    return @cur_app if @cur_app

    say('Сначала выберите программу в списке.')
    nil
  end

  def uninstall_program
    app = need_app or return
    return unless ask("Запустить удаление программы «#{app.name}»?\n\n" \
                                             "Откроется её собственный деинсталлятор. Когда он закончит, " \
                                             'Мусорщик сам поищет оставшиеся файлы и записи реестра.')

    unless Programs.uninstall!(app)
      # деинсталлятора нет (программу уже удалили криво) — сразу ищем остатки, включая запись в списке программ
      exe = Programs.exe_of(app.uninstall)
      why = exe && !File.exist?(exe) ? 'его файла уже нет на диске' : 'Windows не смогла его запустить'
      @prog_info.text = "Деинсталлятор «#{app.name}» не запустился (#{why}). Ищу остатки…"
      search_leftovers(app)
      return
    end
    @prog_info.text = "Идёт удаление «#{app.name}»… Когда деинсталлятор закончит, появятся остатки."
    watch_uninstall(app)
  end

  # Ждём, пока запись программы пропадёт из реестра (до 30 минут), затем ищем остатки
  def watch_uninstall(app)
    started = Time.now
    Glimmer::LibUI.timer(2) do
      if !Programs.key_exists?(app.reg_root, app.reg_view, app.reg_path)
        @apps.delete(app)
        refresh_programs_table
        search_leftovers(app)
        false
      elsif Time.now - started > 1800
        false
      end
    end
  end

  def search_leftovers(app = nil)
    app ||= need_app or return
    @left_title.text = "Ищу остатки «#{app.name}»…"
    @left_table.cell_rows = []
    @left_job = th = Thread.new { Programs.find_leftovers(app) }
    Glimmer::LibUI.timer(0.3) do
      next false unless th.equal?(@left_job)
      next nil if th.alive?

      begin
        show_leftovers(app, th.value)
      rescue StandardError => e
        @left_title.text = "Ошибка поиска: #{e.message}"
      end
      false
    end
  end

  # Остатки программы, которой уже нет в списке: поиск по введённому названию.
  # Ничего не отмечаем сами: по одному имени легко зацепить лишнее.
  def search_leftovers_by_name
    name = @left_name.text.to_s.strip
    return say('Введите название программы (хотя бы 3 буквы), например «Dream Aquarium».') unless Programs.searchable_name?(name)

    @left_title.text = "Ищу остатки «#{name}»…"
    @left_table.cell_rows = []
    @left_job = th = Thread.new { Programs.find_by_name(name) }
    Glimmer::LibUI.timer(0.3) do
      next false unless th.equal?(@left_job)
      next nil if th.alive?

      begin
        app, items, installed = th.value
        show_leftovers(app, items)
        @left_title.text = if items.empty?
                             "Остатков «#{name}» не найдено."
                           else
                             "Похоже на «#{name}»: #{items.size} шт., #{Fmt.size(items.sum { |l| l.size.to_i })}. Отметьте сами то, что узнаёте."
                           end
        unless installed.empty?
          say("Часть найденного относится к установленным программам, она скрыта:\n" +
              installed.first(8).map { |n| "• #{n}" }.join("\n") +
              "\n\nИх удаляйте через список слева.")
        end
      rescue StandardError => e
        @left_title.text = "Ошибка поиска: #{e.message}"
      end
      false
    end
  end

  def show_leftovers(app, items)
    @leftovers = items
    @left_app = app
    kinds = { dir: 'папка', file: 'файл', reg: 'реестр' }
    procs = (Lockers.processes rescue {})
    @left_rows = items.map do |l|
      note = Programs.explain(l)
      if l.kind != :reg && (users = Lockers.running_from(l.path, procs)).any?
        l.checked = false
        keep = users.any? { |p| Lockers.keep_family?(p.pid, procs) }
        note = "⚠ СЕЙЧАС РАБОТАЕТ: #{users.map(&:name).uniq.join(', ')}" +
               (keep ? ' — в вашем списке keep.txt, НЕ удалять' : ' — удалится только после завершения') +
               (note.empty? ? '' : ". #{note}")
      end
      [l.checked, l.path, l.size ? Fmt.size(l.size) : '', kinds[l.kind], l.reason, note]
    end
    order_leftovers
    sum = items.sum { |l| l.size.to_i }
    @left_title.text = if items.empty?
                         "Остатков «#{app.name}» не найдено."
                       else
                         "Остатки «#{app.name}»: #{items.size} шт., #{Fmt.size(sum)}. " \
                           'Отмечено уверенное; остальное проверьте сами.'
                       end
  end

  def sort_leftovers(col)
    sort_toggle(:left, @left_table, col, col == 2)
    order_leftovers
  end

  # Остатки и строки с галочками переставляем вместе: по номеру строки решается, что удалять
  def order_leftovers
    if (col, desc = sort_state(:left))
      by = col == 2 ? ->(i) { @leftovers[i].size } : ->(i) { @left_rows[i][col].to_s.downcase }
      ord = Sorting.order((0...@leftovers.size).to_a, desc, &by)
      @leftovers = @leftovers.values_at(*ord)
      @left_rows = @left_rows.values_at(*ord)
    end
    @left_table.selection = []
    @left_table.cell_rows = @left_rows
    @left_path.text = ''
  end

  def check_all_leftovers(v)
    @left_rows = @left_rows.map { |r| [v] + r[1..] } # новый массив — иначе таблица не перерисуется
    @left_table.cell_rows = @left_rows
  end

  def delete_leftovers
    items = @leftovers.each_with_index.select { |_l, i| @left_rows[i] && @left_rows[i][0] }.map(&:first)
    if items.empty?
      say('Ничего не отмечено.')
      return
    end
    bad = items.find { |l| l.kind != :reg && Programs.protected_path?(l.path) }
    if bad
      say("Это системная папка, её удалять нельзя:\n#{bad.path}")
      return
    end
    list = items.first(12).map { |l| "• #{l.path}" }.join("\n")
    list += "\n… и ещё #{items.size - 12}" if items.size > 12
    return unless ask("Удалить #{items.size} #{Plural.pick(items.size, 'отмеченный остаток', 'отмеченных остатка', 'отмеченных остатков')}?\n\n#{list}\n\n" \
                                             "Файлы и папки уйдут в Корзину, ветки реестра — с копией в\n#{backup_dir}")

    done, failed = Programs.remove_leftovers(items, backup_dir)
    if failed.any? { |l| l.kind != :reg }
      more, failed = force_close_and_retry(failed)
      done += more
    end
    if !failed.empty? && !@admin &&
       ask("Не удалось удалить #{failed.size} шт. — для Program Files и общего реестра нужны права администратора.\n\n" \
           "Удалить их с правами администратора? Windows спросит разрешение.")
      got = Programs.cleanup_elevated(failed, backup_dir)
      if got
        moved = failed.select { |l| got.include?(l.path) }
        done += moved
        failed -= moved
      end
    end
    @kind_cache = nil
    # удалили запись из списка программ — убираем программу и из таблицы
    if @left_app&.reg_path && !Programs.key_exists?(@left_app.reg_root, @left_app.reg_view, @left_app.reg_path)
      @apps.delete(@left_app)
      refresh_programs_table
    end
    left = @leftovers.zip(@left_rows).reject { |l, _r| done.include?(l) }
    @leftovers = left.map(&:first)
    @left_rows = left.map(&:last)
    @left_table.cell_rows = @left_rows
    msg = "Удалено: #{done.size}."
    unless failed.empty?
      msg += "\nНе удалось: #{failed.size} (обычно нужны права администратора или файл занят):\n" +
             failed.first(8).map { |l| "• #{l.path}" }.join("\n")
    end
    @left_title.text = msg.lines.first.strip
    say(msg)
  end

  # Файлы заняты: показать, какие процессы держат, и после «Да» завершить их принудительно и удалить снова.
  # Возвращает [удалённые, оставшиеся].
  def force_close_and_retry(failed)
    files = failed.reject { |l| l.kind == :reg }
    procs = Lockers.find(files.map(&:path))
    return [[], failed] if procs.empty?

    can = procs.reject(&:guard)
    cant = procs.select(&:guard)
    text = +''
    unless can.empty?
      text << "Файлы заняты. Их держат:\n" << can.first(10).map { |p| "• #{Lockers.describe(p)}" }.join("\n")
      text << "\n\nЗавершить эти процессы принудительно и удалить снова?\nНесохранённые данные в них пропадут."
    end
    unless cant.empty?
      text << "\n\n" unless text.empty?
      text << "⚠ Эти процессы завершать нельзя — остатки, которые они держат, останутся:\n" <<
        cant.map { |p| "• #{Lockers.describe(p)}\n   (#{p.guard})" }.join("\n")
    end
    if can.empty?
      say(text)
      return [[], failed]
    end
    return [[], failed] unless ask(text)

    _killed, not_killed = Lockers.kill(can)
    unless not_killed.empty?
      say("Не удалось завершить (возможно, нужны права администратора):\n" +
          not_killed.map { |p| "• #{Lockers.describe(p)}" }.join("\n"))
    end
    done, rest = Programs.remove_leftovers(files, backup_dir)
    [done, rest + failed.select { |l| l.kind == :reg }]
  end

  def open_program_dir
    app = need_app or return
    dir = Programs.install_dir(app)
    dir ? Win32.shell_open('explorer.exe', %("#{dir}")) : say('Папка установки неизвестна.')
  end

  def web_search_program
    app = need_app or return
    q = URI.encode_www_form_component(app.name)
    Win32.shell_open("https://yandex.ru/search/?text=#{q}")
  end
end
