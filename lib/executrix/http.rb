require 'net/https'
require 'nori'
require 'csv'
require 'json'
require 'uri'

module Executrix
  module Http
    extend self

    # Errors raised by Net::HTTP when Salesforce cannot be reached (DNS,
    # refused or reset connection, timeout, cut-off reply, bad TLS certificate).
    NETWORK_ERRORS = [
      SocketError,
      SystemCallError,
      IOError,
      Timeout::Error,
      Net::ProtocolError,
      Net::HTTPBadResponse,
      OpenSSL::SSL::SSLError
    ].freeze

    def login *args
      r = Http::Request.login(*args)
      process_soap_response(nori.parse(process_http_request(r)))
    end

    # Logs in with the OAuth 2.0 Client Credentials flow and returns the same
    # keys as #login (:session_id, :server_url, :instance), so callers can use
    # either login without further changes.
    #
    # Network failures are raised as a RuntimeError, like Salesforce error
    # replies, so callers can handle every login failure the same way. Only the
    # error class is put in the message, never the original message, so the
    # client id and secret cannot leak into logs.
    def oauth_login(domain, client_id, client_secret)
      r = Http::Request.oauth_login(domain, client_id, client_secret)
      body = begin
        process_http_request(r)
      rescue *NETWORK_ERRORS => e
        raise "OAuth login failed: could not reach #{r.host} (#{e.class})"
      end
      process_oauth_response(body)
    end

    def create_job *args
      r = Http::Request.create_job(*args)
      process_xml_response(nori.parse(process_http_request(r)))
    end

    def close_job *args
      r = Http::Request.close_job(*args)
      process_xml_response(nori.parse(process_http_request(r)))
    end

    def add_batch *args
      r = Http::Request.add_batch(*args)
      process_xml_response(nori.parse(process_http_request(r)))
    end

    def query_batch *args
      r = Http::Request.query_batch(*args)
      process_xml_response(nori.parse(process_http_request(r)))
    end

    def query_batch_result_id *args
      r = Http::Request.query_batch_result_id(*args)
      process_xml_response(nori.parse(process_http_request(r)))
    end

    def query_batch_result_data *args
      r = Http::Request.query_batch_result_data(*args)
      normalize_csv(process_http_request(r))
    end

    def add_file_upload_batch instance, session_id, job_id, data, api_version
      headers = {
        'Content-Type' => 'zip/csv',
        'X-SFDC-Session' => session_id}
      r = Http::Request.new(
        :post,
        Http::Request.generic_host(instance),
        "/services/async/#{api_version}/job/#{job_id}/batch",
        data,
        headers)
      process_xml_response(nori.parse(process_http_request(r)))
    end

    def process_http_request(r)
      http = Net::HTTP.new(r.host, 443)
      http.use_ssl = true
      http.verify_mode = r.verify_ssl ? OpenSSL::SSL::VERIFY_PEER : OpenSSL::SSL::VERIFY_NONE
      http_request = Net::HTTP.
      const_get(r.http_method.capitalize).
        new(r.path, r.headers)
      http_request.body = r.body if r.body
      http.request(http_request).body
    end

    private
    def nori
      Nori.new(
        :advanced_typecasting => true,
        :strip_namespaces => true,
        :convert_tags_to => lambda { |tag| tag.snakecase.to_sym })
    end

    def process_xml_response res
      if res[:error]
        raise "#{res[:error][:exception_code]}: #{res[:error][:exception_message]}"
      end

      res.values.first
    end

    def normalize_csv res
      res.gsub(/\n\s+/, "\n")
    end

    def process_soap_response res
      raw_result = res.fetch(:body){res.fetch(:envelope).fetch(:body)}
      raise raw_result[:fault][:faultstring] if raw_result[:fault]

      login_result = raw_result[:login_response][:result]
      instance = Helper.fetch_instance_from_server_url(login_result[:server_url])
      login_result.merge(instance: instance)
    end

    def process_oauth_response(body)
      result = begin
        JSON.parse(body)
      rescue JSON::ParserError, TypeError
        raise 'OAuth login failed: Salesforce reply was not valid JSON'
      end
      raise 'OAuth login failed: unexpected Salesforce reply' unless result.is_a?(Hash)

      if result['error']
        raise "#{result['error']}: #{result['error_description']}"
      end

      access_token = result['access_token']
      instance_url = result['instance_url']
      raise 'OAuth login failed: reply has no access_token' if access_token.to_s.empty?
      raise 'OAuth login failed: reply has no instance_url' if instance_url.to_s.empty?

      {
        session_id: access_token,
        server_url: instance_url,
        instance: Helper.fetch_instance_from_server_url(instance_url)
      }
    end

    class Request
      attr_reader :path
      attr_reader :host
      attr_reader :body
      attr_reader :headers
      attr_reader :http_method
      attr_reader :verify_ssl

      def initialize http_method, host, path, body, headers, verify_ssl = false
        @http_method  = http_method
        @host         = host
        @path         = path
        @body         = body
        @headers      = headers
        @verify_ssl   = verify_ssl
      end

      def self.oauth_login(domain, client_id, client_secret)
        { domain: domain, client_id: client_id, client_secret: client_secret }.each do |name, value|
          raise ArgumentError, "OAuth #{name} is required" if value.to_s.strip.empty?
        end

        host = domain.to_s.strip.sub(%r{\Ahttps?://}, '').chomp('/')
        body = URI.encode_www_form(
          'grant_type'    => 'client_credentials',
          'client_id'     => client_id,
          'client_secret' => client_secret)
        headers = {
          'Content-Type' => 'application/x-www-form-urlencoded',
          'Accept'       => 'application/json'
        }
        Http::Request.new(:post, host, '/services/oauth2/token', body, headers, true)
      end

      def self.login sandbox, username, password, api_version
        body =  %Q{<?xml version="1.0" encoding="utf-8" ?>
        <env:Envelope xmlns:xsd="http://www.w3.org/2001/XMLSchema"
            xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
            xmlns:env="http://schemas.xmlsoap.org/soap/envelope/">
          <env:Body>
            <n1:login xmlns:n1="urn:partner.soap.sforce.com">
              <n1:username>#{username}</n1:username>
              <n1:password>#{password}</n1:password>
            </n1:login>
          </env:Body>
        </env:Envelope>}
        headers = {
          'Content-Type' => 'text/xml; charset=utf-8',
          'SOAPAction' => 'login'
        }
        Http::Request.new(
          :post,
          generic_host(sandbox ? 'test' : 'login'),
          "/services/Soap/u/#{api_version}",
          body,
          headers)
      end

      def self.create_job instance, session_id, operation, sobject, content_type, api_version, external_field = nil
        external_field_line = external_field ?
          "<externalIdFieldName>#{external_field}</externalIdFieldName>" : nil
        body = %Q{<?xml version="1.0" encoding="utf-8" ?>
          <jobInfo xmlns="http://www.force.com/2009/06/asyncapi/dataload">
            <operation>#{operation}</operation>
            <object>#{sobject}</object>
            #{external_field_line}
            <contentType>#{content_type}</contentType>
          </jobInfo>
        }
        headers = {
          'Content-Type' => 'application/xml; charset=utf-8',
          'X-SFDC-Session' => session_id}
        Http::Request.new(
          :post,
          generic_host(instance),
          "/services/async/#{api_version}/job",
          body,
          headers)
      end

      def self.close_job instance, session_id, job_id, api_version
        body = %Q{<?xml version="1.0" encoding="utf-8" ?>
          <jobInfo xmlns="http://www.force.com/2009/06/asyncapi/dataload">
            <state>Closed</state>
          </jobInfo>
        }
        headers = {
          'Content-Type' => 'application/xml; charset=utf-8',
          'X-SFDC-Session' => session_id}
        Http::Request.new(
          :post,
          generic_host(instance),
          "/services/async/#{api_version}/job/#{job_id}",
          body,
          headers)
      end

      def self.add_batch instance, session_id, job_id, data, api_version
        headers = {'Content-Type' => 'text/csv; charset=UTF-8', 'X-SFDC-Session' => session_id}
        Http::Request.new(
          :post,
          generic_host(instance),
          "/services/async/#{api_version}/job/#{job_id}/batch",
          data,
          headers)
      end

      def self.query_batch instance, session_id, job_id, batch_id, api_version
        headers = {'X-SFDC-Session' => session_id}
        Http::Request.new(
          :get,
          generic_host(instance),
          "/services/async/#{api_version}/job/#{job_id}/batch/#{batch_id}",
          nil,
          headers)
      end

      def self.query_batch_result_id instance, session_id, job_id, batch_id, api_version
        headers = {
          'Content-Type' => 'application/xml; charset=utf-8',
          'X-SFDC-Session' => session_id}
        Http::Request.new(
          :get,
          generic_host(instance),
          "/services/async/#{api_version}/job/#{job_id}/batch/#{batch_id}/result",
          nil,
          headers)
      end

      def self.query_batch_result_data(instance,
        session_id,
        job_id,
        batch_id,
        result_id,
        api_version)
        headers = {
          'Content-Type' => 'text/csv; charset=UTF-8',
          'X-SFDC-Session' => session_id}
        Http::Request.new(
          :get,
          generic_host(instance),
          "/services/async/#{api_version}" \
            "/job/#{job_id}/batch/#{batch_id}/result/#{result_id}",
          nil,
          headers)
      end

      def self.generic_host prefix
        "#{prefix}.salesforce.com"
      end
    end
  end
end