# frozen_string_literal: true
# Дерево файлов и быстрый обход диска через FindFirstFileExW.
require_relative 'win32'

class FsNode
  attr_accessor :name, :size, :files, :dirs, :children, :parent, :error, :virtual
  attr_reader :dir

  def initialize(name, parent, dir, size = 0)
    @name = name
    @parent = parent
    @dir = dir
    @size = size
    @files = dir ? 0 : 1
    @dirs = 0
    @children = dir ? [] : nil
    @error = false
  end

  def dir? = @dir

  def path
    return @name if @parent.nil?

    pp = @parent.path
    pp.end_with?('\\') ? pp + @name : "#{pp}\\#{@name}"
  end

  def depth
    d = 0
    n = self
    d += 1 while (n = n.parent)
    d
  end

  def ancestor_of?(other)
    n = other
    while n
      return true if n.equal?(self)

      n = n.parent
    end
    false
  end

  # Убрать узел из дерева (после удаления в Корзину) и пересчитать родителей.
  def detach!
    return unless @parent

    @parent.children.delete_if { |c| c.equal?(self) }
    n = @parent
    while n
      n.size -= @size
      n.files -= @files
      n.dirs -= @dirs + (dir? ? 1 : 0)
      n = n.parent
    end
    @parent = nil
  end
end

class FsScanner
  FILE_ATTRIBUTE_DIRECTORY = 0x10
  FILE_ATTRIBUTE_REPARSE_POINT = 0x400
  FIND_EX_INFO_BASIC = 1
  FIND_EX_SEARCH_NAME_MATCH = 0
  FIND_FIRST_EX_LARGE_FETCH = 2
  FIND_DATA_SIZE = 600
  SMALL_FILE = 512 * 1024 # файлы меньше — в общий узел «мелкие файлы»
  DOT = '.'.encode(Encoding::UTF_16LE).freeze
  DOTDOT = '..'.encode(Encoding::UTF_16LE).freeze

  attr_reader :root, :files_count, :dirs_count, :bytes, :errors, :current, :elapsed

  def initialize(path)
    path = path.tr('/', '\\') # пути вида C:/x (из Ruby) WinAPI-поиск не понимает
    path += '\\' if path =~ /\A[A-Za-z]:\z/
    @root = FsNode.new(path, nil, true)
    @files_count = 0
    @dirs_count = 0
    @bytes = 0
    @errors = 0
    @current = path
    @cancel = false
    @done = false
  end

  def cancel! = (@cancel = true)
  def cancelled? = @cancel
  def done? = @done

  def run
    t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    buf = Fiddle::Pointer.malloc(FIND_DATA_SIZE, Fiddle::RUBY_FREE)
    order = [] # каталоги в порядке обхода — для подсчёта итогов снизу вверх
    stack = [[@root, @root.name]]
    until stack.empty? || @cancel
      node, dir_path = stack.pop
      order << node
      @current = dir_path
      scan_dir(node, dir_path, buf, stack)
    end
    # итоги: дети обойдены позже родителей, поэтому идём с конца
    order.reverse_each do |n|
      p = n.parent
      next unless p

      p.size += n.size
      p.files += n.files
      p.dirs += n.dirs + 1
    end
    sort_tree(@root)
    @elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
  ensure
    @done = true
  end

  private

  def scan_dir(node, dir_path, buf, stack)
    base = dir_path.end_with?('\\') ? dir_path : "#{dir_path}\\"
    pattern = base.start_with?('\\\\') ? "#{base}*" : "\\\\?\\#{base}*"
    h = Win32::K32.FindFirstFileExW(Win32.w(pattern), FIND_EX_INFO_BASIC, buf,
                                    FIND_EX_SEARCH_NAME_MATCH, nil, FIND_FIRST_EX_LARGE_FETCH)
    if Win32.invalid_handle?(h)
      node.error = true
      @errors += 1
      return
    end
    small_size = 0
    small_count = 0
    begin
      loop do
        attrs, _ct, _at, _wt, hi, lo = buf[0, 36].unpack('VQ<Q<Q<VV')
        if attrs & FILE_ATTRIBUTE_DIRECTORY != 0
          raw = buf[44, 520].force_encoding(Win32::UTF16)
          name16 = raw[0, raw.index(Win32::NUL16) || 260]
          unless name16 == DOT || name16 == DOTDOT
            name = name16.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
            child = FsNode.new(name, node, true)
            node.children << child
            @dirs_count += 1
            stack << [child, base + name] if attrs & FILE_ATTRIBUTE_REPARSE_POINT == 0
          end
        else
          size = (hi << 32) | lo
          node.size += size
          node.files += 1
          @files_count += 1
          @bytes += size
          if size >= SMALL_FILE
            raw = buf[44, 520].force_encoding(Win32::UTF16)
            name = raw[0, raw.index(Win32::NUL16) || 260].encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
            node.children << FsNode.new(name, node, false, size)
          else
            small_size += size
            small_count += 1
          end
        end
        break if Win32::K32.FindNextFileW(h, buf).zero? || @cancel
      end
    ensure
      Win32::K32.FindClose(h)
    end
    return if small_count.zero?

    # мелкие файлы не храним поштучно (экономия памяти) — один общий узел
    v = FsNode.new("[мелкие файлы: #{small_count}]", node, false, small_size)
    v.files = small_count
    v.virtual = true
    node.children << v
  end

  def sort_tree(root)
    stack = [root]
    until stack.empty?
      n = stack.pop
      n.children.sort_by! { |c| -c.size }
      n.children.each { |c| stack << c if c.dir? }
    end
  end
end
