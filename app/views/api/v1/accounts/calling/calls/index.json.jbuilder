# [ALPHNOLOGY] the Calls page list (dashboard/stores/callHistory.js)
json.payload @calls do |call|
  json.partial! 'api/v1/models/calling/call_record', call: call
end
json.meta do
  json.count @calls.total_count
  json.current_page @calls.current_page
  json.total_pages @calls.total_pages
end
