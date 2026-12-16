-- Exercise real discovery + transport with cooperative producer/writer coroutines.
-- No TCP or hub required; channel sends deliberately do not yield (like cosock).
package.path = './bridge/?.lua;./vendor/lua_libs/lua_libs-api_v21/?.lua;' .. package.path
collectgarbage = function() return 100 end
local workers, sleeps = {}, 0
package.preload.log = function()
  return {info=function() end, warn=function() end, error=function() end}
end
package.preload['st.json'] = function() return require 'dkjson' end
package.preload.st_bridge_config = function() return {host='broker.test', bridge_key='burst'} end
package.preload.cosock = function()
  return {
    spawn=function(fn, name) workers[name]=coroutine.create(fn) end,
    socket={sleep=function() sleeps=sleeps+1; coroutine.yield() end},
    channel={new=function()
      local q={}
      return {send=function(_, item) q[#q+1]=item; return true end},
        {receive=function()
          while #q==0 do coroutine.yield() end
          return table.remove(q, 1)
        end}
    end},
  }
end
local bridge=require 'st_bridge'
bridge.attach({NAME='burst', lifecycle_dispatcher={dispatch=function() end},
  call_on_schedule=function() end})
local attributes={switch='on',level=50,hue=50,saturation=50,colorTemperature=3000,power=10,energy=1}
for i=1,160 do
  local caps={}
  for _, id in ipairs({'switch','switchLevel','colorControl','colorTemperature','powerMeter','energyMeter','refresh'}) do
    caps[#caps+1]={id=id}
  end
  local d={id='burst-'..i, label='Burst lamp '..i, network_type='DEVICE_ZIGBEE',
    profile={components={main={id='main', capabilities=caps}}}}
  function d:get_latest_state(_, _, attr) return attributes[attr] end
  bridge.devices[d.id]=d
end
local mqtt=bridge.mqtt
local publications={}
local wire={}
function wire:send(data)
  local pos=2
  while (data:byte(pos) & 128)~=0 do pos=pos+1 end
  pos=pos+1
  local n=(data:byte(pos)<<8)|data:byte(pos+1)
  publications[data:sub(pos+2,pos+1+n)]=data:sub(pos+2+n)
  return #data
end
function wire:close() error('discovery must not disconnect') end
mqtt.sock=wire; mqtt.connected=true
local function resume(co)
  local ok, err=coroutine.resume(co)
  assert(ok, tostring(err))
end
local function discover(fn)
  publications={}
  local producer=coroutine.create(fn)
  repeat
    resume(producer)
    assert(mqtt.queued<=1024 and mqtt.queued_bytes<=2097152, 'queue bound exceeded')
    resume(workers['st_bridge mqtt writer'])
  until coroutine.status(producer)=='dead'
  assert(mqtt.connected and mqtt.queued==0 and mqtt.queued_bytes==0, 'discovery did not drain')
  for i=1,160 do
    local id='burst-'..i
    assert(publications['homeassistant/light/stb_'..id..'_main_light/config'], 'missing discovery '..id)
    assert(publications['homeassistant/sensor/stb_'..id..'_main_last_event/config'], 'missing diagnostic '..id)
    assert(publications['stb/'..id..'/main/colorControl/hs']=='180.0,50.0', 'missing cached color '..id)
    assert(publications['stb/'..id..'/availability']=='online', 'missing availability '..id)
  end
end
discover(function() mqtt.opts.on_connect(mqtt) end)
discover(function() mqtt.opts.on_message('homeassistant/status','online',true) end)
assert(sleeps>=4, 'test did not exercise backpressure on both discovery paths')
print('OK - 160-device reconnect and HA rediscovery bursts stayed connected and bounded')
