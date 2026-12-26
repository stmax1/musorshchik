# frozen_string_literal: true
# Вызовы WinAPI через Fiddle: обход папок, диски, Корзина, MessageBox.
require 'fiddle'
require 'fiddle/import'

module Win32
  module K32
    extend Fiddle::Importer
    dlload 'kernel32.dll'
    extern 'void* FindFirstFileExW(void*, int, void*, int, void*, unsigned int)'
    extern 'int FindNextFileW(void*, void*)'
    extern 'int FindClose(void*)'
    extern 'unsigned int GetLogicalDrives()'
    extern 'unsigned int GetDriveTypeW(void*)'
    extern 'int GetDiskFreeSpaceExW(void*, void*, void*, void*)'
    extern 'int GetVolumeInformationW(void*, void*, unsigned int, void*, void*, void*, void*, unsigned int)'
  end

  module Shell32
    extend Fiddle::Importer
    dlload 'shell32.dll'
    extern 'int SHFileOperationW(void*)'
    extern 'int IsUserAnAdmin()'
    extern 'intptr_t ShellExecuteW(void*, void*, void*, void*, void*, int)'
  end

  module Shell32Ex
    extend Fiddle::Importer
    dlload 'shell32.dll'
    extern 'int ShellExecuteExW(void*)'
    extern 'long SetCurrentProcessExplicitAppUserModelID(void*)'
  end

  # Свой AppUserModelID: иначе панель задач Windows 11 берёт значок у exe процесса (rubyw.exe внутри
  # распакованного exe — безликий значок), а не у окна. Вызывать до создания окна.
  def self.set_app_id(id)
    Shell32Ex.SetCurrentProcessExplicitAppUserModelID(w(id))
  rescue StandardError
    nil
  end

  module K32Proc
    extend Fiddle::Importer
    dlload 'kernel32.dll'
    extern 'unsigned int WaitForSingleObject(void*, unsigned int)'
    extern 'int GetExitCodeProcess(void*, void*)'
    extern 'int CloseHandle(void*)'
  end

  # Открыть файл/программу как двойным кликом (деинсталлятор сам попросит права, если нужно)
  def self.shell_open(exe, params = '')
    Shell32.ShellExecuteW(nil, w('open'), w(exe.to_s), w(params.to_s), nil, 1) > 32
  end

  # Запуск консольной программы без окна и ожидание завершения. Возвращает код выхода или nil.
  def self.run_hidden(exe, params, timeout_ms = 60_000, verb: 'open')
    info = Fiddle::Pointer.malloc(112, Fiddle::RUBY_FREE)
    info[0, 112] = "\0" * 112
    file = w(exe)
    par = w(params)
    verb_w = w(verb)
    info[0, 4] = [112].pack('V')
    info[4, 4] = [0x40].pack('V') # SEE_MASK_NOCLOSEPROCESS
    # окно-родитель: иначе запрос UAC (verb runas) уходит в фон
    info[8, 8] = [User32.GetForegroundWindow.to_i].pack('Q<') if verb == 'runas'
    info[16, 8] = [Fiddle::Pointer[verb_w].to_i].pack('Q<')
    info[24, 8] = [Fiddle::Pointer[file].to_i].pack('Q<')
    info[32, 8] = [Fiddle::Pointer[par].to_i].pack('Q<')
    info[48, 4] = [0].pack('V') # SW_HIDE
    return nil if Shell32Ex.ShellExecuteExW(info).zero?

    hproc = info[104, 8].unpack1('Q<')
    return 0 if hproc.zero?

    K32Proc.WaitForSingleObject(hproc, timeout_ms)
    code = Fiddle::Pointer.malloc(4, Fiddle::RUBY_FREE)
    K32Proc.GetExitCodeProcess(hproc, code)
    K32Proc.CloseHandle(hproc)
    code[0, 4].unpack1('V')
  end

  # Запуск программы с запросом прав администратора (окно UAC). true — запущено.
  # hwnd — окно программы: без него Windows показывает запрос UAC в фоне (только мигает в панели задач)
  def self.run_as_admin(exe, params, hwnd = nil)
    @last_runas_code = Shell32.ShellExecuteW(hwnd, w('runas'), w(exe), w(params), nil, 1)
    File.write(File.join(ENV['TEMP'].to_s, 'musor-runas.log'), "#{Time.now} code=#{@last_runas_code} hwnd=#{hwnd.inspect} exe=#{exe} params=#{params}\n", mode: 'a') rescue nil
    @last_runas_code > 32
  end

  def self.last_runas_code = @last_runas_code

  # Путь к нашему exe (Ocran). ENV['OCRAN_EXECUTABLE'] у русских имён приходит «кракозябрами»
  # (UTF-8, прочитанный как cp1251, иногда дважды) — тогда чиним кодировку, а если не вышло,
  # берём путь exe родительского процесса (Ocran-заглушка запускает rubyw.exe).
  def self.self_exe
    raw = ENV['OCRAN_EXECUTABLE']
    return nil if raw.nil? || raw.empty?

    s = raw.dup
    3.times do
      return s if File.exist?(s)

      begin
        s = s.encode('Windows-1251').force_encoding('UTF-8')
        break unless s.valid_encoding?
      rescue EncodingError
        break
      end
    end
    parent_exe || raw
  end

  def self.parent_exe
    require 'win32ole'
    wmi = WIN32OLE.connect('winmgmts:\\\\.\\root\\cimv2')
    ppid = nil
    wmi.ExecQuery("SELECT ParentProcessId FROM Win32_Process WHERE ProcessId=#{Process.pid}").each { |p| ppid = p.ParentProcessId }
    return nil unless ppid

    path = nil
    wmi.ExecQuery("SELECT ExecutablePath FROM Win32_Process WHERE ProcessId=#{ppid}").each { |p| path = p.ExecutablePath }
    path && File.exist?(path) ? path : nil
  rescue StandardError
    nil
  end

  # Понятная причина, почему запуск с правами не удался (код ShellExecute)
  def self.runas_reason(code = @last_runas_code)
    case code
    when 5 then 'В окне Windows «Разрешить этому приложению вносить изменения?» нажали «Нет» (или закрыли его).'
    when 2, 3 then 'Windows не нашёл файл программы — возможно, Мусорщик.exe переместили или удалили, пока он был открыт.'
    when 0, 8 then 'Windows не хватило памяти для запуска.'
    else "Код ошибки Windows: #{code}."
    end
  end

  module User32
    extend Fiddle::Importer
    dlload 'user32.dll'
    extern 'int MessageBoxW(void*, void*, void*, unsigned int)'
    extern 'void* LoadImageW(void*, void*, unsigned int, int, int, unsigned int)'
    extern 'intptr_t SendMessageW(void*, unsigned int, uintptr_t, intptr_t)'
    extern 'int GetSystemMetrics(int)'
    extern 'short GetAsyncKeyState(int)'
    extern 'void* GetForegroundWindow()'
    extern 'int EnumChildWindows(void*, void*, intptr_t)'
    extern 'int GetClassNameW(void*, void*, int)'
    extern 'int PostMessageW(void*, unsigned int, uintptr_t, intptr_t)'
    extern 'int GetClientRect(void*, void*)'
  end

  # Первое дочернее окно нужного класса (например SysTabControl32 — вкладки libui)
  def self.find_child(hwnd, cls)
    found = nil
    buf = Fiddle::Pointer.malloc(256, Fiddle::RUBY_FREE)
    cb = Fiddle::Closure::BlockCaller.new(Fiddle::TYPE_INT, [Fiddle::TYPE_VOIDP, Fiddle::TYPE_INTPTR_T]) do |h, _|
      n = User32.GetClassNameW(h, buf, 128)
      name = buf[0, n * 2].force_encoding(UTF16).encode(Encoding::UTF_8)
      if name == cls
        found = h
        0
      else
        1
      end
    end
    User32.EnumChildWindows(hwnd, cb, 0)
    found
  end

  # Ширина столбцов таблицы долями от её ширины. Через LVM, а не uiTableColumnSetWidth: та раздвигает окно
  def self.column_widths(list_hwnd, parts)
    rect = Fiddle::Pointer.malloc(16, Fiddle::RUBY_FREE)
    User32.GetClientRect(list_hwnd, rect)
    width = rect[8, 4].unpack1('l') - User32.GetSystemMetrics(2) # без полосы прокрутки
    return false if width < 200

    parts.each_with_index { |p, i| User32.SendMessageW(list_hwnd, 0x101E, i, (width * p).to_i) } # LVM_SETCOLUMNWIDTH
    true
  end

  TCM_GETCURSEL = 0x130B
  TCM_GETITEMRECT = 0x130A

  def self.tab_index(tab_hwnd) = User32.SendMessageW(tab_hwnd, TCM_GETCURSEL, 0, 0)

  # Переключить вкладку как кликом мыши (libui сам переключает страницу только по клику)
  def self.click_tab(tab_hwnd, index)
    rect = Fiddle::Pointer.malloc(16, Fiddle::RUBY_FREE)
    return false if User32.SendMessageW(tab_hwnd, TCM_GETITEMRECT, index, rect.to_i).zero?

    l, t, r, b = rect[0, 16].unpack('l<4')
    pos = (((t + b) / 2) << 16) | ((l + r) / 2)
    User32.PostMessageW(tab_hwnd, 0x201, 1, pos)
    User32.PostMessageW(tab_hwnd, 0x202, 0, pos)
    true
  end

  # Нажата ли клавиша/кнопка сейчас (VK_XBUTTON1=5 «назад», VK_XBUTTON2=6 «вперёд»)
  def self.key_down?(vk)
    User32.GetAsyncKeyState(vk) & 0x8000 != 0
  end

  def self.foreground?(hwnd)
    User32.GetForegroundWindow.to_i == hwnd.to_i
  end

  IMAGE_ICON = 1
  LR_LOADFROMFILE = 0x10
  WM_SETICON = 0x80

  # Ставит иконку окну: большую (Alt+Tab, панель задач) и маленькую (заголовок)
  # Значок кнопки в панели задач Win11: при своём AppUserModelID панель берёт значок не из
  # WM_SETICON, а из свойств окна (RelaunchIconResource) — иначе «пустое окошко».
  # Указываем на сам Мусорщик.exe (в нём значок), а не на распаковку во временной папке.
  module Shell32Prop
    extend Fiddle::Importer
    dlload 'shell32.dll'
    extern 'long SHGetPropertyStoreForWindow(void*, void*, void*)'
  end

  APPMODEL_FMTID = [0x9F4C2855, 0x9F79, 0x4B39, 0xA8, 0xD0, 0xE1, 0xD4, 0x2D, 0xE1, 0xD5, 0xF3].freeze
  IID_IPROPERTYSTORE = [0x886D8EEB, 0x8CF2, 0x4446, 0x8D, 0x02, 0xCD, 0xBA, 0x1D, 0xBD, 0xCF, 0x99].freeze

  def self.guid_bytes(g)
    g.pack('VvvC8')
  end

  def self.set_window_appmodel(hwnd, app_id:, icon:, command:, name:)
    iid = Fiddle::Pointer[guid_bytes(IID_IPROPERTYSTORE)]
    out = Fiddle::Pointer.malloc(8, Fiddle::RUBY_FREE)
    return false unless Shell32Prop.SHGetPropertyStoreForWindow(hwnd, iid, out).zero?

    store = Fiddle::Pointer.new(out[0, 8].unpack1('Q'))
    vtbl = Fiddle::Pointer.new(store[0, 8].unpack1('Q'))
    fn = ->(i) { vtbl[i * 8, 8].unpack1('Q') }
    set_value = Fiddle::Function.new(fn.(6), [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP], Fiddle::TYPE_LONG)
    commit = Fiddle::Function.new(fn.(7), [Fiddle::TYPE_VOIDP], Fiddle::TYPE_LONG)
    release = Fiddle::Function.new(fn.(2), [Fiddle::TYPE_VOIDP], Fiddle::TYPE_LONG)
    keep = []
    put = lambda do |pid, str|
      key = Fiddle::Pointer[guid_bytes(APPMODEL_FMTID) + [pid].pack('V')]
      s = Fiddle::Pointer[w(str)]
      keep << s << key
      pv = Fiddle::Pointer[[31, 0, 0, 0, s.to_i, 0].pack('vvvvQQ')] # VT_LPWSTR
      keep << pv
      set_value.call(store, key, pv)
    end
    put.(2, command) # RelaunchCommand
    put.(3, icon)    # RelaunchIconResource
    put.(4, name)    # RelaunchDisplayNameResource
    put.(5, app_id)  # ID — последним
    commit.call(store)
    release.call(store)
    true
  rescue StandardError => e
    warn "appmodel: #{e.message}"
    false
  end

  def self.set_window_icon(hwnd, ico_path)
    path = w(ico_path)
    big_px = [User32.GetSystemMetrics(11), 32].max   # SM_CXICON
    small_px = [User32.GetSystemMetrics(49), 16].max # SM_CXSMICON
    big = User32.LoadImageW(nil, path, IMAGE_ICON, big_px * 2, big_px * 2, LR_LOADFROMFILE)
    small = User32.LoadImageW(nil, path, IMAGE_ICON, small_px, small_px, LR_LOADFROMFILE)
    User32.SendMessageW(hwnd, WM_SETICON, 1, big.to_i) unless big.null?
    User32.SendMessageW(hwnd, WM_SETICON, 0, small.to_i) unless small.null?
  end

  UTF16 = Encoding::UTF_16LE
  NUL16 = "\0".encode(UTF16).freeze

  def self.w(str)
    (str + "\0").encode(UTF16)
  end

  INVALID_HANDLES = [-1, 2**64 - 1, 2**32 - 1].freeze

  def self.invalid_handle?(ptr)
    v = ptr.to_i
    v.zero? || INVALID_HANDLES.include?(v)
  end

  # ---- диски ----
  DRIVE_TYPES = { 2 => 'Съёмный', 3 => 'Локальный', 4 => 'Сетевой', 5 => 'CD/DVD', 6 => 'RAM' }.freeze

  def self.drives
    mask = K32.GetLogicalDrives
    ('A'..'Z').each_with_index.filter_map do |letter, i|
      next if mask[i].zero?

      root = "#{letter}:\\"
      type = K32.GetDriveTypeW(w(root))
      next unless DRIVE_TYPES.key?(type)

      total, free = disk_space(root)
      label = volume_label(root)
      { root: root, type: DRIVE_TYPES[type], total: total, free: free, label: label }
    end
  end

  def self.disk_space(root)
    free_avail = Fiddle::Pointer.malloc(8, Fiddle::RUBY_FREE)
    total = Fiddle::Pointer.malloc(8, Fiddle::RUBY_FREE)
    free = Fiddle::Pointer.malloc(8, Fiddle::RUBY_FREE)
    ok = K32.GetDiskFreeSpaceExW(w(root), free_avail, total, free)
    return [nil, nil] if ok.zero?

    [total[0, 8].unpack1('Q<'), free[0, 8].unpack1('Q<')]
  end

  def self.volume_label(root)
    buf = Fiddle::Pointer.malloc(522, Fiddle::RUBY_FREE)
    ok = K32.GetVolumeInformationW(w(root), buf, 261, nil, nil, nil, nil, 0)
    return '' if ok.zero?

    s = buf[0, 522].force_encoding(UTF16)
    i = s.index(NUL16) || 0
    s[0, i].encode(Encoding::UTF_8)
  rescue StandardError
    ''
  end

  def self.admin?
    Shell32.IsUserAnAdmin != 0
  rescue StandardError
    false
  end

  # ---- MessageBox ----
  MB_YESNO = 0x4
  MB_ICONWARNING = 0x30
  MB_ICONINFO = 0x40
  MB_DEFBUTTON2 = 0x100
  MB_TASKMODAL = 0x2000
  MB_TOPMOST = 0x40000
  IDYES = 6

  def self.confirm(text, caption)
    User32.MessageBoxW(nil, w(text), w(caption),
                       MB_YESNO | MB_ICONWARNING | MB_DEFBUTTON2 | MB_TASKMODAL | MB_TOPMOST) == IDYES
  end

  def self.info(text, caption)
    User32.MessageBoxW(nil, w(text), w(caption), MB_ICONINFO | MB_TASKMODAL | MB_TOPMOST)
  end

  # ---- Корзина ----
  FO_DELETE = 3
  FOF_NOCONFIRMATION = 0x10
  FOF_ALLOWUNDO = 0x40
  FOF_WANTNUKEWARNING = 0x4000

  # Удаляет в Корзину. Если файл в Корзину не помещается, Windows сама спросит
  # про безвозвратное удаление (FOF_WANTNUKEWARNING). Возвращает true при успехе.
  def self.recycle(path)
    from = (path + "\0\0").encode(UTF16)
    from_ptr = Fiddle::Pointer[from]
    op = Fiddle::Pointer.malloc(56, Fiddle::RUBY_FREE)
    op[0, 56] = "\0" * 56
    op[8, 4] = [FO_DELETE].pack('V')
    op[16, 8] = [from_ptr.to_i].pack('Q<')
    op[32, 2] = [FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_WANTNUKEWARNING].pack('v')
    rc = Shell32.SHFileOperationW(op)
    aborted = op[36, 4].unpack1('V') != 0
    rc.zero? && !aborted
  end

  def self.show_in_explorer(path)
    Process.spawn(%(explorer.exe /select,"#{path}"))
  rescue StandardError
    nil
  end
end
