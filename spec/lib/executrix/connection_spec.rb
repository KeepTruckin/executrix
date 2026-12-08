#encoding: utf-8
require 'spec_helper'

describe Executrix::Connection do
  let(:subject) { described_class.new nil, nil, nil, nil }

  {
    login: 0,
    create_job: 4,
    close_job: 1,
    query_batch: 2,
    query_batch_result_id: 2,
    query_batch_result_data: 3,
  }.each do |method_name, num_of_params|
    describe "##{method_name}" do
      it 'delegates correctly to Http class' do
        allow(Executrix::Helper).to receive(:parse_csv).and_return([])
        expect(Executrix::Http)
          .to receive(method_name)
          .and_return({})
        subject.send(method_name, *Array.new(num_of_params))
      end
    end
  end

  describe '#login with OAuth' do
    let(:oauth) do
      { domain: 'keeptruckin.my.salesforce.com',
        client_id: 'client-id',
        client_secret: 'client-secret' }
    end
    let(:oauth_connection) { described_class.new(nil, nil, '33.0', false, oauth) }
    let(:org_id) { '00D50000000IehZ' }
    let(:oauth_reply) do
      { session_id: "#{org_id}!AQcAQH0dMHZfz972Szmpkb58",
        server_url: 'https://keeptruckin.my.salesforce.com',
        instance: 'keeptruckin.my' }
    end

    it 'calls the OAuth login and not the SOAP login' do
      expect(Executrix::Http).to receive(:oauth_login)
        .with('keeptruckin.my.salesforce.com', 'client-id', 'client-secret')
        .and_return(oauth_reply)
      expect(Executrix::Http).not_to receive(:login)

      oauth_connection.login
    end

    it 'keeps the session id and instance for later calls' do
      allow(Executrix::Http).to receive(:oauth_login).and_return(oauth_reply)

      oauth_connection.login

      expect(oauth_connection.instance_variable_get(:@session_id)).to eq(oauth_reply[:session_id])
      expect(oauth_connection.instance_variable_get(:@instance)).to eq('keeptruckin.my')
    end

    it 'returns the OrgId from the OAuth access token' do
      allow(Executrix::Http).to receive(:oauth_login).and_return(oauth_reply)

      expect(oauth_connection.login.org_id).to eq(org_id)
    end

    it 'uses the SOAP login when no OAuth settings are given' do
      soap_connection = described_class.new('user', 'pass', '33.0', false)
      expect(Executrix::Http).to receive(:login)
        .with(false, 'user', 'pass', '33.0')
        .and_return(oauth_reply)
      expect(Executrix::Http).not_to receive(:oauth_login)

      soap_connection.login
    end
  end

  describe '.connect' do
    it 'passes the OAuth settings on to the connection' do
      oauth = { domain: 'd', client_id: 'i', client_secret: 's' }
      connection = instance_double(described_class, login: :logged_in)
      expect(described_class).to receive(:new)
        .with('u', 'p', '33.0', false, oauth)
        .and_return(connection)

      expect(described_class.connect('u', 'p', '33.0', false, oauth)).to eq(:logged_in)
    end
  end

  describe '#add_query' do
    it 'delegates correctly to Http class' do
      expect(Executrix::Http).to receive(:add_batch)
          .and_return({})
      subject.add_query(nil, nil)
    end
  end

  describe '#org_id' do
    it 'raises exception when not logged in' do
      expect {subject.org_id}.to raise_error(RuntimeError)
    end

    it 'returns correct OrgId after login' do
      org_id = '00D50000000IehZ'
      expect(Executrix::Http)
      .to receive(:login)
      .and_return({session_id: "#{org_id}!AQcAQH0dMHZfz972Szmpkb58urFRkgeBGsxL_QJWwYMfAbUeeG7c1E6LYUfiDUkWe6H34r1AAwOR8B8fLEz6n04NPGRrq0FM"})
      expect(subject.login.org_id).to eq(org_id)
    end
  end


  describe '#add_batch' do
    it 'delegates correctly to underlying classes' do
      expect(Executrix::Http).to receive(:add_batch)
          .and_return({})
      expect(Executrix::Helper).to receive(:records_to_csv)
        .and_return('My,Awesome,CSV')
      subject.add_batch(nil, [{'non_emtpy' => 'records'}])
    end

    it 'returns -1 for nil input' do
      return_code = subject.add_batch(nil, nil)
      expect(return_code).to eq(-1)
    end

    it 'returns -1 for empty input' do
      return_code = subject.add_batch(nil, [])
      expect(return_code).to eq(-1)
    end
  end

  describe '#query_batch_result_id' do
    let(:job_id) {"12345"}
    let(:batch_id) {"67890"}

    context 'with a single page of results' do
      let(:single_result) {{:result=>"M75200000001Vgt", :@xmlns=>"http://www.force.com/2009/06/asyncapi/dataload"}}
      it 'returns the result_id as a string' do
        expect(Executrix::Http).to receive(:query_batch_result_id).
          with(nil, nil, job_id, batch_id, nil).
          and_return(single_result)

        expect(subject.query_batch_result_id(job_id, batch_id)).to eq(single_result)
      end
    end

    context 'with an array of page of results' do
      let(:multiple_result) {{:result=>["752M00000001Vgt", "752M00000001Vgy"], :@xmlns=>"http://www.force.com/2009/06/asyncapi/dataload"}}
      it 'returns the resu lt_id as a string' do
        expect(Executrix::Http).to receive(:query_batch_result_id).
          with(nil, nil, job_id, batch_id, nil).
          and_return(multiple_result)

        expect(subject.query_batch_result_id(job_id, batch_id)).to eq(multiple_result)
      end
    end
  end
end
