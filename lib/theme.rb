# frozen_string_literal: true

require 'fiddle'
require 'fiddle/import'
require 'fileutils'

# Светлая / тёмная тема для окна libui на Windows.
# libui сама тёмную тему не умеет, поэтому:
#  - заголовок окна — DwmSetWindowAttribute(DWMWA_USE_IMMERSIVE_DARK_MODE);
#  - кнопки, списки, поля, прокрутки — системные тёмные темы (SetWindowTheme "DarkMode_*");
#  - фон окон-контейнеров libui и цвет надписей — свой обработчик сообщений
#    (WM_ERASEBKGND, WM_CTLCOLOR*), подменяем оконную процедуру контейнеров;
#  - ярлычки вкладок (SysTabControl32 тёмной темы не имеет) — рисуем сами в WM_PAINT.
# Выбор хранится в %APPDATA%\Musorshchik\theme.
module Theme
  module_function

  DARK = { bg: [32, 32, 32], ctl: [43, 43, 43], text: [232, 232, 232], dim: [160, 160, 160],
           border: [70, 70, 70], tab_sel: [58, 58, 58] }.freeze

  module U
    extend Fiddle::Importer
    dlload 'user32.dll'
    extern 'long long SetWindowLongPtrW(void*, int, long long)'
    extern 'long long CallWindowProcW(long long, void*, unsigned int, unsigned long long, long long)'
    extern 'long long SendMessageW(void*, unsigned int, unsigned long long, long long)'
    extern 'int EnumChildWindows(void*, void*, long long)'
    extern 'int GetClassNameW(void*, void*, int)'
    extern 'long GetWindowLongW(void*, int)'
    extern 'int GetClientRect(void*, void*)'
    extern 'int FillRect(void*, void*, void*)'
    extern 'int FrameRect(void*, void*, void*)'
    extern 'void* BeginPaint(void*, void*)'
    extern 'int EndPaint(void*, void*)'
    extern 'int DrawTextW(void*, void*, int, void*, unsigned int)'
    extern 'int RedrawWindow(void*, void*, void*, unsigned int)'
    extern 'int InvalidateRect(void*, void*, int)'
    extern 'long long GetParent(void*)'
    extern 'long long FindWindowExW(long long, long long, void*, void*)'
    extern 'void* GetWindowDC(void*)'
    extern 'int ReleaseDC(void*, void*)'
    extern 'int GetWindowRect(void*, void*)'
    extern 'unsigned long GetWindowThreadProcessId(long long, void*)'
  end

  module G
    extend Fiddle::Importer
    dlload 'gdi32.dll'
    extern 'void* CreateSolidBrush(unsigned long)'
    extern 'unsigned long SetTextColor(void*, unsigned long)'
    extern 'unsigned long SetBkColor(void*, unsigned long)'
    extern 'int SetBkMode(void*, int)'
    extern 'void* SelectObject(void*, void*)'
    extern 'int PatBlt(void*, int, int, int, int, unsigned long)'
    extern 'void* CreateCompatibleDC(void*)'
    extern 'void* CreateCompatibleBitmap(void*, int, int)'
    extern 'int BitBlt(void*, int, int, int, int, void*, int, int, unsigned long)'
    extern 'int DeleteDC(void*)'
    extern 'int DeleteObject(void*)'
  end

  module UX
    extend Fiddle::Importer
    dlload 'uxtheme.dll'
    extern 'long SetWindowTheme(void*, void*, void*)'
  end

  module Dwm
    extend Fiddle::Importer
    dlload 'dwmapi.dll'
    extern 'long DwmSetWindowAttribute(void*, unsigned int, void*, unsigned int)'
  end

  ROW_BG = [28, 28, 28].freeze # строки таблиц: белое после инверсии → 0, затем OR 28 → 28
  WM_ERASEBKGND = 0x14
  WM_PAINT = 0x0F
  WM_GETFONT = 0x31
  CTLCOLOR = { 0x133 => :ctl, 0x134 => :ctl, 0x135 => :bg, 0x136 => :bg, 0x138 => :bg }.freeze
  GWLP_WNDPROC = -4
  GWL_STYLE = -16

  def file
    File.join(ENV['APPDATA'].to_s, 'Musorshchik', 'theme')
  end

  def dark?
    @dark = (File.read(file).strip == 'dark' rescue false) if @dark.nil?
    @dark
  end

  def save(dark)
    @dark = dark
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, dark ? 'dark' : 'light')
  rescue StandardError
    nil
  end

  def cref(rgb) = rgb[0] | (rgb[1] << 8) | (rgb[2] << 16)

  def brush(key)
    @brushes ||= {}
    @brushes[key] ||= G.CreateSolidBrush(cref(DARK[key]))
  end

  def w(s) = Fiddle::Pointer["#{s}\0".encode('UTF-16LE')]

  def class_of(h)
    buf = Fiddle::Pointer.malloc(256, Fiddle::RUBY_FREE)
    n = U.GetClassNameW(h, buf, 128)
    buf[0, n * 2].force_encoding('UTF-16LE').encode('UTF-8')
  end

  def children(root)
    list = []
    cb = Fiddle::Closure::BlockCaller.new(Fiddle::TYPE_INT, [Fiddle::TYPE_VOIDP, Fiddle::TYPE_LONG_LONG]) do |h, _l|
      list << h.to_i
      1
    end
    U.EnumChildWindows(root, cb, 0)
    list
  end

  # Применить текущую тему ко всему окну (можно вызывать повторно)
  def apply(root)
    root = root.to_i
    @procs ||= {}
    dark = dark?
    flag = Fiddle::Pointer[[dark ? 1 : 0].pack('l')]
    Dwm.DwmSetWindowAttribute(root, 20, flag, 4) rescue nil
    hook(root, :container)
    util_windows.each { |h| hook(h, :container) }
    children(root).each do |h|
      cls = class_of(h)
      case cls
      when 'libui_uiContainerClass' then hook(h, :container)
      when 'SysTabControl32' then hook(h, :tabs)
      when 'Button'
        type = U.GetWindowLongW(h, GWL_STYLE) & 0xF
        if [2, 3, 4, 5, 6, 7, 9].include?(type) # флажки, переключатели, рамки — текст цветом родителя
          dark ? UX.SetWindowTheme(h, w(''), w('')) : UX.SetWindowTheme(h, nil, nil)
        else
          UX.SetWindowTheme(h, dark ? w('DarkMode_Explorer') : nil, nil)
        end
      when 'ComboBox', 'Edit'
        UX.SetWindowTheme(h, dark ? w('DarkMode_CFD') : nil, nil)
      when 'msctls_updown32'
        UX.SetWindowTheme(h, dark ? w('DarkMode_Explorer') : nil, nil)
      when 'SysListView32'
        (@listviews ||= {})[h] = true
        hook(h, :listview)
        UX.SetWindowTheme(h, w(dark ? 'DarkMode_Explorer' : 'Explorer'), nil)
        bg = 0xFFFFFF # в тёмной теме фон тоже белый: строки инвертируются, остальное закрашиваем сами
        U.SendMessageW(h, 0x1001, 0, bg)                              # LVM_SETBKCOLOR
        U.SendMessageW(h, 0x1026, 0, bg)                              # LVM_SETTEXTBKCOLOR
        U.SendMessageW(h, 0x1024, 0, dark ? cref(DARK[:text]) : 0)    # LVM_SETTEXTCOLOR
        hdr = U.SendMessageW(h, 0x101F, 0, 0)                         # LVM_GETHEADER
        UX.SetWindowTheme(hdr, dark ? w('DarkMode_ItemsView') : nil, nil) unless hdr.zero?
      end
    end
    U.RedrawWindow(root, nil, nil, 0x1 | 0x4 | 0x80 | 0x400) # INVALIDATE|ERASE|ALLCHILDREN|FRAME
  rescue StandardError => e
    warn "theme: #{e.message}"
  end

  # Скрытые служебные окна libui (HWND_MESSAGE) нашего процесса: таблицы шлют уведомления
  # (WM_NOTIFY) не контейнеру, а окну, под которым их создали — служебному окну libui.
  def util_windows
    @util ||= begin
      list = []
      h = 0
      pidbuf = Fiddle::Pointer.malloc(4, Fiddle::RUBY_FREE)
      [-3, 0].each do |parent|
      h = 0
      loop do
        h = U.FindWindowExW(parent, h, nil, nil)
        break if h.zero?

        U.GetWindowThreadProcessId(h, pidbuf)
        next unless pidbuf[0, 4].unpack1('L') == Process.pid

        cls = class_of(h)
        list << h if cls.start_with?('libui') && cls != 'libui_uiWindowClass'
      end
      end
      list
    end
  end

  # Подмена оконной процедуры (один раз на окно); в светлой теме всё уходит в исходную
  def hook(h, kind)
    return if @procs.key?(h)

    old = nil
    cb = Fiddle::Closure::BlockCaller.new(Fiddle::TYPE_LONG_LONG,
                                          [Fiddle::TYPE_VOIDP, Fiddle::TYPE_UINT, Fiddle::TYPE_UINTPTR_T, Fiddle::TYPE_LONG_LONG]) do |hw, msg, wp, lp|
      r = nil
      begin
        r = handle(kind, hw, msg, wp, lp, old) if dark?
      rescue StandardError => e
        r = nil
      end
      r.nil? ? U.CallWindowProcW(old, hw, msg, wp, lp) : r
    end
    old = U.SetWindowLongPtrW(h, GWLP_WNDPROC, cb.to_i)
    @procs[h] = [cb, old]
  end

  def handle(kind, hw, msg, wp, lp, old)
    return table_notify(hw, msg, wp, lp, old) if msg == 0x4E && kind == :container
    return header_notify(lp) if msg == 0x4E && kind == :listview
    if (key = CTLCOLOR[msg])
      hdc = Fiddle::Pointer.new(wp)
      G.SetTextColor(hdc, cref(DARK[:text]))
      G.SetBkColor(hdc, cref(DARK[key]))
      G.SetBkMode(hdc, 2) # OPAQUE
      return brush(key).to_i
    end
    if msg == WM_ERASEBKGND && kind != :listview
      rc = Fiddle::Pointer.malloc(16, Fiddle::RUBY_FREE)
      U.GetClientRect(hw, rc)
      U.FillRect(Fiddle::Pointer.new(wp), rc, brush(:bg))
      return 1
    end
    return paint_tabs(hw) if kind == :tabs && msg == WM_PAINT
    return paint_listview(hw, old) if kind == :listview && msg == WM_PAINT
    return 1 if kind == :listview && msg == WM_ERASEBKGND
    return nc_border(hw, old, msg, wp, lp) if kind == :listview && msg == 0x85 # WM_NCPAINT

    if kind == :container && msg == WM_PAINT
      ps = Fiddle::Pointer.malloc(72, Fiddle::RUBY_FREE)
      hdc = U.BeginPaint(hw, ps)
      rc = Fiddle::Pointer.malloc(16, Fiddle::RUBY_FREE)
      U.GetClientRect(hw, rc)
      U.FillRect(hdc, rc, brush(:bg))
      U.EndPaint(hw, ps)
      return 0
    end
    if kind == :container && msg == 0x318 # WM_PRINTCLIENT — фон для дочерних элементов
      rc = Fiddle::Pointer.malloc(16, Fiddle::RUBY_FREE)
      U.GetClientRect(hw, rc)
      U.FillRect(Fiddle::Pointer.new(wp), rc, brush(:bg))
      return 0
    end

    nil
  end

  # Заголовки столбцов: тёмная тема красит фон, а текст оставляет чёрным
  def header_notify(lp)
    nm = Fiddle::Pointer.new(lp)
    return nil unless nm[16, 4].unpack1('l') == -12 # NM_CUSTOMDRAW

    case nm[24, 4].unpack1('L')
    when 0x1 then 0x20 # CDDS_PREPAINT → CDRF_NOTIFYITEMDRAW
    when 0x10001       # CDDS_ITEMPREPAINT
      G.SetTextColor(Fiddle::Pointer.new(nm[32, 8].unpack1('Q')), cref(DARK[:text]))
      0
    end
  end

  # Таблицы libui рисует строки сама системными цветами (белый фон, чёрный текст).
  # В тёмной теме после отрисовки строки инвертируем её (белое → чёрное, текст → белый)
  # и подмешиваем серый, чтобы фон совпадал с ROW_BG. Выделенную строку не трогаем.
  def table_notify(hw, _msg, wp, lp, old)
    nm = Fiddle::Pointer.new(lp)
    from = nm[0, 8].unpack1('Q')
    code = nm[16, 4].unpack1('l')
    return nil unless code == -12 && @listviews&.key?(from) # NM_CUSTOMDRAW от таблицы

    stage = nm[24, 4].unpack1('L')
    if stage == 0x10001 # CDDS_ITEMPREPAINT
      return U.CallWindowProcW(old, hw, 0x4E, wp, lp) | 0x10 # + CDRF_NOTIFYPOSTPAINT
    elsif stage == 0x10002 # CDDS_ITEMPOSTPAINT
      item = nm[56, 8].unpack1('Q')
      selected = U.SendMessageW(from, 0x102C, item, 2) & 2 != 0 # LVM_GETITEMSTATE / LVIS_SELECTED
      unless selected
        hdc = Fiddle::Pointer.new(nm[32, 8].unpack1('Q'))
        l, t, r, b = nm[40, 16].unpack('l4')
        G.PatBlt(hdc, l, t, r - l, b - t, 0x550009) # DSTINVERT
        old_br = G.SelectObject(hdc, brush_rgb(ROW_BG))
        G.PatBlt(hdc, l, t, r - l, b - t, 0xFA0089) # D | P
        G.SelectObject(hdc, old_br)
      end
      return 0
    end
    nil
  end

  # Таблица: рисуем её в память (WM_PRINTCLIENT — libui рисует строки как обычно),
  # строки (кроме выделенной) инвертируем и подмешиваем серый, потом выводим на экран разом.
  def paint_listview(hw, old)
    ps = Fiddle::Pointer.malloc(72, Fiddle::RUBY_FREE)
    hdc = U.BeginPaint(hw, ps)
    rc = Fiddle::Pointer.malloc(16, Fiddle::RUBY_FREE)
    U.GetClientRect(hw, rc)
    _, _, cw, ch = rc[0, 16].unpack('l4')
    mem = G.CreateCompatibleDC(hdc)
    bmp = G.CreateCompatibleBitmap(hdc, cw, ch)
    prev = G.SelectObject(mem, bmp)
    U.FillRect(mem, rc, brush_rgb([255, 255, 255])) # белое под строками после инверсии станет тёмным
    U.CallWindowProcW(old, hw, 0x318, mem.to_i, 0x4 | 0x8) # WM_PRINTCLIENT: CLIENT|ERASEBKGND
    top = U.SendMessageW(hw, 0x1027, 0, 0)      # LVM_GETTOPINDEX
    per = U.SendMessageW(hw, 0x1028, 0, 0) + 2  # LVM_GETCOUNTPERPAGE
    total = U.SendMessageW(hw, 0x1004, 0, 0)    # LVM_GETITEMCOUNT
    ir = Fiddle::Pointer.malloc(16, Fiddle::RUBY_FREE)
    br = brush_rgb(ROW_BG)
    max_r = 0
    max_b = 0
    min_l = cw
    (top...[top + per, total].min).each do |i|
      ir[0, 16] = [0, 0, 0, 0].pack('l4')               # LVIR_BOUNDS
      next if U.SendMessageW(hw, 0x100E, i, ir.to_i).zero? # LVM_GETITEMRECT
      l, t, r, b = ir[0, 16].unpack('l4')
      max_r = r if r > max_r
      min_l = l if l < min_l
      max_b = b if b > max_b
      next if U.SendMessageW(hw, 0x102C, i, 2) & 2 != 0 # выделенная строка — как есть
      G.PatBlt(mem, l, t, r - l, b - t, 0x550009)        # DSTINVERT
      ob = G.SelectObject(mem, br)
      G.PatBlt(mem, l, t, r - l, b - t, 0xFA0089)        # D | P
      G.SelectObject(mem, ob)
    end
    # всё, что не строки (справа от колонок и ниже последней строки), — тёмным
    hdr = U.SendMessageW(hw, 0x101F, 0, 0)
    hdr_b = 0
    unless hdr.zero?
      hr = Fiddle::Pointer.malloc(16, Fiddle::RUBY_FREE)
      U.GetClientRect(hdr, hr)
      hdr_b = hr[12, 4].unpack1('l')
    end
    max_b = hdr_b if max_b < hdr_b
    fill = Fiddle::Pointer.malloc(16, Fiddle::RUBY_FREE)
    fill[0, 16] = [max_r, hdr_b, cw, ch].pack('l4')
    U.FillRect(mem, fill, br) if max_r < cw
    fill[0, 16] = [0, max_b, cw, ch].pack('l4')
    U.FillRect(mem, fill, br) if max_b < ch
    fill[0, 16] = [0, hdr_b, min_l, ch].pack('l4')
    U.FillRect(mem, fill, br) if min_l.positive? && min_l < cw
    G.BitBlt(hdc, 0, 0, cw, ch, mem, 0, 0, 0xCC0020)     # SRCCOPY
    G.SelectObject(mem, prev)
    G.DeleteObject(bmp)
    G.DeleteDC(mem)
    U.EndPaint(hw, ps)
    0
  end

  # Рамка таблицы: системная рисуется цветом фона (белым) — обводим своей
  def nc_border(hw, old, msg, wp, lp)
    U.CallWindowProcW(old, hw, msg, wp, lp)
    wr = Fiddle::Pointer.malloc(16, Fiddle::RUBY_FREE)
    U.GetWindowRect(hw, wr)
    l, t, r, b = wr[0, 16].unpack('l4')
    dc = U.GetWindowDC(hw)
    rc = Fiddle::Pointer[[0, 0, r - l, b - t].pack('l4')]
    U.FrameRect(dc, rc, brush(:border))
    rc[0, 16] = [1, 1, r - l - 1, b - t - 1].pack('l4')
    U.FrameRect(dc, rc, brush_rgb(ROW_BG))
    U.ReleaseDC(hw, dc)
    0
  end

  def brush_rgb(rgb)
    @rgb_brushes ||= {}
    @rgb_brushes[rgb] ||= G.CreateSolidBrush(cref(rgb))
  end

  # Ярлычки вкладок в тёмной теме рисуем сами
  def paint_tabs(hw)
    ps = Fiddle::Pointer.malloc(72, Fiddle::RUBY_FREE)
    hdc = U.BeginPaint(hw, ps)
    rc = Fiddle::Pointer.malloc(16, Fiddle::RUBY_FREE)
    U.GetClientRect(hw, rc)
    U.FillRect(hdc, rc, brush(:bg))
    font = U.SendMessageW(hw, WM_GETFONT, 0, 0)
    G.SelectObject(hdc, font) unless font.zero?
    G.SetBkMode(hdc, 1) # TRANSPARENT
    count = U.SendMessageW(hw, 0x1304, 0, 0) # TCM_GETITEMCOUNT
    sel = U.SendMessageW(hw, 0x130B, 0, 0)   # TCM_GETCURSEL
    buf = Fiddle::Pointer.malloc(256, Fiddle::RUBY_FREE)
    count.times do |i|
      ir = Fiddle::Pointer.malloc(16, Fiddle::RUBY_FREE)
      U.SendMessageW(hw, 0x130A, i, ir.to_i) # TCM_GETITEMRECT
      item = Fiddle::Pointer[[1, 0, 0, 0, buf.to_i, 120, 0, 0].pack('VVVVQllQ')]
      U.SendMessageW(hw, 0x133C, i, item.to_i) # TCM_GETITEMW
      U.FillRect(hdc, ir, brush(i == sel ? :tab_sel : :bg))
      U.FrameRect(hdc, ir, brush(:border))
      G.SetTextColor(hdc, cref(DARK[i == sel ? :text : :dim]))
      U.DrawTextW(hdc, buf, -1, ir, 0x25) # CENTER|VCENTER|SINGLELINE
    end
    U.EndPaint(hw, ps)
    0
  end
end
