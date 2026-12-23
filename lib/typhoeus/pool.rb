# frozen_string_literal: true

require 'thread'

module Typhoeus

  # The easy pool stores already initialized
  # easy handles for future use. This is useful
  # because creating them is expensive.
  #
  # @api private
  module Pool
    @mutex = Mutex.new
    @pid = Process.pid

    # Releases easy into the pool. The easy handle is
    # reset before it gets back in.
    #
    # The easy must be idle: another thread can take it as soon as it is in
    # the pool. From an on_complete callback, use {recycle} and call {add}
    # after the callback returned.
    #
    # @example Release easy.
    #   Typhoeus::Pool.release(easy)
    #
    # @example Clean up instead of pooling.
    #   Typhoeus::Pool.release(easy, :cleanup => true)
    def self.release(easy, cleanup: false)
      add(easy) if recycle(easy, cleanup: cleanup)
    end

    # Reset the easy without making it available to other threads. This also
    # writes its cookies to the configured jar.
    #
    # @example Reset an easy.
    #   Typhoeus::Pool.recycle(easy)
    #
    # @return [ Boolean ] Whether the easy can be added to the pool.
    def self.recycle(easy, cleanup: false)
      reset_after_fork

      if cleanup
        easy.cleanup
        return false
      end

      clear_cookies(easy)
      easy.reset
      true
    rescue StandardError => e
      # Ethon 0.19+ refuses to reset handles created before a fork.
      raise unless defined?(Ethon::Errors::ForkSafety) && e.is_a?(Ethon::Errors::ForkSafety)
      false
    end

    # Put a recycled easy into the pool, or free it when the pool is full.
    #
    # @example Add a recycled easy.
    #   Typhoeus::Pool.add(easy)
    #
    # @return [ void ]
    def self.add(easy)
      reset_after_fork

      discarded = nil
      @mutex.synchronize do
        if max_size && easies.length >= max_size
          discarded = easy
        else
          easies << easy
        end
      end
      cleanup_discarded(discarded) if discarded
    end

    # Return an easy from the pool.
    #
    # @example Return easy.
    #   Typhoeus::Pool.get
    #
    # @return [ Ethon::Easy ] The easy.
    def self.get
      reset_after_fork
      @mutex.synchronize { easies.pop } || Ethon::Easy.new
    end

    # Clear the pool and release the native easy handles it owns.
    #
    # @example Clear the pool.
    #   Typhoeus::Pool.clear
    #
    # @return [ Array<Ethon::Easy> ] The now empty pool.
    def self.clear
      reset_after_fork
      cleared = @mutex.synchronize do
        current = easies.dup
        easies.clear
        current
      end

      cleared.each do |easy|
        begin
          easy.cleanup
        rescue StandardError
          # Clearing the pool is best effort. A handle that cannot be freed
          # must not keep the other pooled handles alive.
        end
      end

      cleared_multis = @mutex.synchronize do
        current = multis.dup
        multis.clear
        current
      end

      cleared_multis.each { |multi| cleanup_multi(multi) }

      easies
    end

    # Pop a multi handle from the pool, or create one when the pool is empty.
    #
    # A pooled handle keeps the connection cache of the hydra that released
    # it, so the next hydra reuses TLS connections instead of opening new
    # ones.
    #
    # @example Get a multi.
    #   Typhoeus::Pool.get_multi
    #
    # @param [ Hash ] options Ethon::Multi options used when a new handle is
    #   created. Ignored for a pooled handle, which keeps its own options.
    #
    # @return [ Ethon::Multi ] The multi handle.
    def self.get_multi(options = {})
      reset_after_fork
      @mutex.synchronize { multis.pop } || Ethon::Multi.new(options)
    end

    # Release a multi handle into the pool, or free it when the pool is full
    # or disabled.
    #
    # @example Release a multi.
    #   Typhoeus::Pool.release_multi(multi)
    #
    # @param [ Ethon::Multi ] multi The multi handle.
    #
    # @return [ Ethon::Multi ] The released handle.
    def self.release_multi(multi)
      reset_after_fork

      limit = max_multi_size
      if limit == 0
        cleanup_multi(multi)
        return multi
      end

      discarded = nil
      @mutex.synchronize do
        if limit && multis.size >= limit
          discarded = multi
        else
          multis << multi
        end
      end

      cleanup_multi(discarded) if discarded
      multi
    end

    # Use yielded easy, will be released automatically afterwards.
    #
    # @example Use easy.
    #   Typhoeus::Pool.with_easy do |easy|
    #     # use easy
    #   end
    def self.with_easy(&block)
      easy = get
      yield easy
    ensure
      release(easy) if easy
    end

    private

    # Drop state inherited from a parent process. The previous mutex may have
    # been locked by a thread that does not exist after the fork, so it is
    # replaced without locking it to avoid a deadlock.
    def self.reset_after_fork
      return if @pid == Process.pid

      # Replace the lock before publishing the new pid so a thread that sees
      # the new pid cannot pick up the inherited lock.
      @mutex = Mutex.new
      @easies = []
      @multis = []
      @pid = Process.pid
    end

    def self.max_size
      Typhoeus::Config.max_idle_easies if defined?(Typhoeus::Config)
    end

    # Free an easy that does not fit into the pool. Hydra can add easies from
    # an on_complete callback. Raising there aborts the hydra run and leaves
    # every other request without a response, so keep the reset handle pooled
    # instead when Ethon rejects the cleanup. The pool may temporarily exceed
    # max_idle_easies; a later release or Pool.clear frees the handle.
    def self.cleanup_discarded(easy)
      easy.cleanup
    rescue Ethon::Errors::EthonError
      @mutex.synchronize { easies << easy }
    end

    def self.easies
      @easies ||= []
    end

    def self.multis
      @multis ||= []
    end

    def self.max_multi_size
      Typhoeus::Config.max_idle_multis if defined?(Typhoeus::Config)
    end

    def self.cleanup_multi(multi)
      multi.cleanup
    rescue StandardError
      # Freeing a handle is best effort. A handle inherited across a fork is
      # dropped instead of freed.
    end

    # Flush cookies to the configured jar and clear them from the handle.
    # libcurl builds without cookie support reject CURLOPT_COOKIELIST; that
    # must not prevent the handle from being recycled.
    def self.clear_cookies(easy)
      easy.cookielist = "flush"
      easy.cookielist = "all"
    rescue StandardError => e
      raise unless defined?(Ethon::Errors::UnsupportedOption) &&
        e.is_a?(Ethon::Errors::UnsupportedOption)
    end
  end
end
