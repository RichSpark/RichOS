// A single batched leaf mesh per crown. Vary depth, curl and inclination.
function placePlant({height,spread,seed=1,tree=false,leaves=tree?1400:42,color=0x53743a}) {
  const T=THREE, root=new T.Group(), p=[],colors=[],idx=[];
  const rand=()=>((seed=(Math.imul(1664525,seed)+1013904223)>>>0)/4294967296);
  const bark=new T.MeshStandardMaterial({color:tree?0x614839:0x496036,roughness:.91});
  function stem(a,b,r) {
    const axis=b.clone().sub(a);
    const m=new T.Mesh(new T.CylinderGeometry(r*.55,r,axis.length(),9),bark);
    m.position.lerpVectors(a,b,.5);
    m.quaternion.setFromUnitVectors(new T.Vector3(0,1,0),axis.normalize());
    m.castShadow=true;
    root.add(m);
  }
  const fork=new T.Vector3(0,height*.33,0);
  stem(new T.Vector3(),fork,height*(tree?.022:.009));
  const branches=tree?36:leaves;
  const tips=[];
  const length=Math.min(height,spread)*(tree?.055:.23);
  for(let i=0;i<branches;i++) {
    const t=(i+.5)/branches, a=i*2.39996, reach=(spread/2-length)*Math.sqrt(1-t*t)*(.62+.38*rand());
    const tip=new T.Vector3(reach*Math.cos(a),height*(.32+.64*t),reach*Math.sin(a));
    stem(fork,tip,height*(tree?.005:.003));
    tips.push(tip);
  }
  for(let i=0;i<leaves;i++) {
    const tip=tips[i%tips.length].clone();
    if(tree)tip.add(new T.Vector3(rand()-.5,rand()-.5,rand()-.5).multiplyScalar(spread*.26));
    const a=tree?rand()*Math.PI*2:Math.atan2(tip.z,tip.x);
    const size=length*(.6+.4*rand()), tilt=rand()-.48;
    const pigment=new T.Color(color).multiplyScalar(.53+rand()*.86);
    for(let j=0;j<=6;j++) {
      const t=j/6, width=Math.sin(Math.PI*t)*size*.26;
      for(const k of [-1,0,1]) {
        const across=k*width, along=size*t;
        const n=p.length/3;
        p.push(tip.x+along*Math.cos(a)-across*Math.sin(a),
          tip.y+size*(.35*Math.sin(t*Math.PI)+tilt*t)-Math.abs(across)*.38,
          tip.z+along*Math.sin(a)+across*Math.cos(a));
        colors.push(pigment.r,pigment.g*(k===0?1.2:1),pigment.b);
        if(j && k!==-1)idx.push(n-4,n-1,n,n,n-3,n-4);
      }
    }
  }
  const geo=new T.BufferGeometry();
  geo.setAttribute("position",new T.Float32BufferAttribute(p,3));
  geo.setAttribute("color",new T.Float32BufferAttribute(colors,3));
  geo.setIndex(idx);
  geo.computeVertexNormals();
  const canopy=new T.Mesh(geo,new T.MeshStandardMaterial({vertexColors:true,side:T.DoubleSide,roughness:.78}));
  canopy.castShadow=canopy.receiveShadow=true;
  root.add(canopy);
  return root;
}
