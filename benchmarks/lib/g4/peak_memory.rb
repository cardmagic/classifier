module G4
  class PeakMemory
    def initialize(proc_dir: '/proc/self')
      @status_path = File.join(proc_dir, 'status')
      @clear_refs_path = File.join(proc_dir, 'clear_refs')
    end

    def measure(&)
      return unmeasured(&) unless File.readable?(@status_path)

      start = status_bytes('VmRSS')
      since = reset_peak ? 'training_start' : 'process_start'
      yield
      { start_rss_bytes: start, peak_rss_bytes: status_bytes('VmHWM'), peak_rss_since: since }
    end

    private

    def unmeasured
      yield
      { start_rss_bytes: nil, peak_rss_bytes: nil, peak_rss_since: nil }
    end

    def reset_peak
      File.write(@clear_refs_path, '5')
      true
    rescue SystemCallError
      false
    end

    def status_bytes(field)
      kilobytes = File.read(@status_path)[/^#{field}:\s+(\d+) kB$/, 1]
      kilobytes && (Integer(kilobytes) * 1024)
    end
  end
end
