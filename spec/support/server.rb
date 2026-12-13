#!/usr/bin/env ruby
# frozen_string_literal: true

require 'json'
require 'zlib'
require 'sinatra/base'
require 'rack/typhoeus'

TESTSERVER = Sinatra.new do
  # Test server: allow requests for arbitrary Host headers, such as the
  # resolve list test, instead of answering them with a 403.
  set :host_authorization, { :permitted_hosts => [] }

  set :logging, false
  # The params decoder reads the request body. Buffer it so the routes can
  # still read what the client sent.
  use Rack::RewindableInput::Middleware if defined?(Rack::RewindableInput::Middleware)
  use Rack::Typhoeus::Middleware::ParamsDecoder

  # Sinatra parses some request bodies before the route runs. Rewind so the
  # routes can assert on the body that was actually sent.
  def read_request_body
    body = request.body
    body.rewind if body.respond_to?(:rewind)
    body.read
  end

  post '/file' do
    {
      'content-type' => params[:file][:type],
      'filename' => params[:file][:filename],
      'content' => params[:file][:tempfile].read,
      'request-content-type' => request.env['CONTENT_TYPE']
    }.to_json
  end

  put '/file' do
    {
      'content-type' => params[:file][:type],
      'filename' => params[:file][:filename],
      'content' => params[:file][:tempfile].read,
      'request-content-type' => request.env['CONTENT_TYPE'],
      'request-method' => request.env['REQUEST_METHOD']
    }.to_json
  end

  get '/multiple-headers' do
    [200, { 'Set-Cookie' => %w[ foo bar ], 'Content-Type' => 'text/plain' }, ['']]
  end

  get '/cookies-test' do
    [200, { 'Set-Cookie' => %w(foo=bar bar=foo), 'Content-Type' => 'text/plain' }, ['']]
  end

  get '/cookies-test2' do
    [200, { 'Set-Cookie' => %w(foo2=bar bar2=foo), 'Content-Type' => 'text/plain' }, ['']]
  end

  get '/fail_forever' do
    error 500, "oh noes!"
  end

  get '/slow' do
    sleep 0.2
    "slow"
  end

  counts = Hash.new(0)
  counts_mutex = Mutex.new

  get '/count/:key' do
    counts_mutex.synchronize do
      counts[params[:key]] += 1
      counts[params[:key]].to_s
    end
  end

  get '/redirect' do
    status 302
    headers 'Location' => '/'
    body ''
  end

  get '/bad_redirect' do
    status 302
    headers 'Location' => '/bad_redirect'
    body ''
  end

  get '/auth_basic/:username/:password' do
    @auth ||=  Rack::Auth::Basic::Request.new(request.env)
    # Check that we've got a basic auth, and that it's credentials match the ones
    # provided in the request
    if @auth.provided? && @auth.basic? && @auth.credentials == [ params[:username], params[:password] ]
      # auth is valid - confirm it
      true
    else
      # invalid auth - request the authentication
      response['WWW-Authenticate'] = %(Basic realm="Testing HTTP Auth")
      throw(:halt, [401, "Not authorized\n"])
    end
  end

  get '/auth_ntlm' do
    # we're just checking for the existence if NTLM auth header here. It's validation
    # is too troublesome and really doesn't bother is much, it's up to libcurl to make
    # it valid
    response['WWW-Authenticate'] = 'NTLM'
    is_ntlm_auth = /^NTLM/ =~ request.env['HTTP_AUTHORIZATION']
    true if is_ntlm_auth
    throw(:halt, [401, "Not authorized\n"]) if !is_ntlm_auth
  end

  get '/gzipped' do
    response['Content-Encoding'] = 'gzip'
    Zlib.gzip(request.env.to_json)
  end

  get '/empty' do
    [200, { 'Content-Type' => 'text/plain' }, ['']]
  end

  get '/big' do
    kb = 1024
    str = (32..126).map(&:chr).cycle.take(50 * kb).join
    [200, { 'Content-Type' => 'text/plain', 'X-Expected-Size' => str.bytesize.to_s }, [str]]
  end

  get '/**' do
    sleep params["delay"].to_i if params.has_key?("delay")
    request.env.merge!(:body => read_request_body).to_json
  end

  head '/**' do
    sleep params["delay"].to_i if params.has_key?("delay")
  end

  put '/**' do
    request.env.merge!(:body => read_request_body).to_json
  end

  post '/**' do
    request.env.merge!(:body => read_request_body).to_json
  end

  delete '/**' do
    request.env.merge!(:body => read_request_body).to_json
  end

  patch '/**' do
    request.env.merge!(:body => read_request_body).to_json
  end

  options '/**' do
    request.env.merge!(:body => read_request_body).to_json
  end
end
