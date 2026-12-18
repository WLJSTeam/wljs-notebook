//default plug for a server object
window.server = undefined;

interpretate.anonymous = async (d, org) => {
  console.log('Anonimous symbol: ' + JSON.stringify(d));  

  let name;
  let associationQ = false;
  //check it is a plain symbol
  if (d instanceof Array) {
    //possibly an association
    // we don't know for sure
    name = d[0];
    associationQ = true;
  } else {
    name = d;   //symbol
  }

  let data;
  let packed = false;

  //request it from the server
  console.log('sending request to a server... for '+name);
  if (!server || !server?.kernel) {
    console.log('no evaluation kernel available, trying master...');
    data = await server.getSymbol(name); //get the data
  } else {
    if (!server.kernel.connected) {
      console.log('no evaluation connected kernel available, trying master...');
      data = await server.getSymbol(name); //get the data
    } else {
      console.log('fetching from evaluation kernel');
      try {
        data = await server.kernel.getSymbol(name); //get the data
      } catch(err) {
        throw (`Symbol ${name} is not a dynamic symbol nor is defined on the frontend`);
      }
    }
  }
  
  //check for strings 
  let symbolQ = typeof data === 'string';

  if (symbolQ) {
    if (data.charAt(0) == "'") symbolQ = false;
    if (isNumeric(data)) symbolQ = false;
  }

  //if it is a undefined structure
  if ((symbolQ && !(data in core)) || typeof data == 'undefined') {
    console.log('checking... '+name);
    throw('symbol '+data+' is not defined in any contextes and packing on frontend'); 
  }

  //if already requested
  if (name in core) {
    console.log('it was already requested');
    return interpretate(d, org);
  }

  if (!associationQ) {
    //normal, typical path - plain symbol
    core[name] = async (args, env) => {
      const data = await interpretate(core[name].data, env);
      if (env.root && !env.novirtual) core[name].instances[env.root.uid] = env.root; 
      return data;
    }
  
    core[name].update = async (args, env) => {
      //cache good for numerics
      if (env.useCache) {
        if (!core[name].cached || core[name].currentData != core[name].data) {
          core[name].cached = await interpretate(core[name].data, env);
          core[name].currentData = core[name].data; //just copy the reference
        } 
        return core[name].cached;
      }
      const data = await interpretate(core[name].data, env);
      return data;
    }      
  } else {
    //if this is an accociation
    core[name] = async (args, env) => {
      const key = await interpretate(args[0], env);
      let data = await interpretate(core[name].data, env);
      if (env.root && !env.novirtual) core[name].instances[env.root.uid] = env.root; 
      return data[key];
    }
  
    core[name].update = async (args, env) => {
      const key = await interpretate(args[0], env);
      let data = await interpretate(core[name].data, env);
      return data[key];
    }      
  }

  core[name].destroy = async (args, env) => {
    delete core[name].instances[env.root.uid];
  }  

  core[name].data = data; //get the data

  //subscribe to it
  server.kernel.addTracker(name);
  server.kernel.trackedSymbols[name] = true;

  //allow instancing
  core[name].virtual = true;
  core[name].instances = {};

  //interpretate it AGAIN
  return interpretate(d, org);
}

//aka Hold with extra features
core.Offload = (args, env) => {
  if (args.length > 1) {
      //alternative path - checking options
      //do it in ugly superfast way
      if (args[1][1] === "'Static'") {
          if (args[1][2] && args[1][2] != 'False') {
              return interpretate(args[0], {...env, static: true});
          }
      } else if (args.length > 2) {
          if (args[2][1] === "'Static'") {
              if (args[2][2] && args[2][2] != 'False') {
                  return interpretate(args[0], {...env, static: true});
              }                
          }
      }
  }

  return interpretate(args[0], env);
}

core.Offload.update = (args, env) => {
  
  if (args.length > 1) {
      //alternative path - checking options
      //do it in ugly superfast way

      //Volitile -> False -> Reject updates

      //low-level optimizations, we dont' need to spend time on parsing options
      
      if (args[1][1] === "'Volatile'") {
          if (!args[1][2] || args[1][2] != 'True') {
              console.log('Update was rejected (Nonvolatile)');
              return;
          }
      } else if (args.length > 2) {
 
          if (args[2][1] === "'Volatile'") {
              if (!args[2][2] || args[2][2] != 'True') {
                  console.log('Update was rejected (Nonvolatile)');
                  return;
              }                
          }
      }
  }

  return interpretate(args[0], env);
}

core.Offload.destroy = (args, env) => {
  return interpretate(args[0], env);
}