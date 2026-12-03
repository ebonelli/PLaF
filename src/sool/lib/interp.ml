open Ds
open ReM
open Parser_plaf.Ast
open Parser_plaf.Parser

(* params * body * super * fields *)
type method_decl = string list*expr*string*string list

type method_env = (string*method_decl) list

type decl = 
  | ClassD of string*string list*method_env 
  | IfaceD of method_env

type decl_env = (string*decl) list

(* Global holding the store *)
let g_store = Store.empty_store 20 (NumVal 0)

(* Global holding class declarations *)
let g_class_and_iface_env : decl_env ref = ref [("object",ClassD ("",[],[]))]

(* Predicate to determine if a class name is defined *)
let rec class_defined c_name cs =
  match c_name,cs with
  | "object",_ -> true
  | _,[] -> false
  | _,Class (name,_super,_impl,_fields,_methods)::cs'  ->
    c_name=name || class_defined c_name cs'
  | _,Interface(_,_)::cs' -> 
    class_defined c_name cs'
  | _, Module(_,_,_)::cs' ->
    class_defined c_name cs'
  
 
(* Initialize contents of g_class_env variable  *)

let initialize_class_and_iface_env cs =      
  (* Return all visible fields from class c_name *)
  let rec get_fields =
    fun c_name class_decls ->
      match class_decls with
      | [] -> returnE []
      | Class (name,super,_impl,fields,_methods)::_ when name=c_name ->
        if class_defined super cs
        then get_fields super cs >>? fun fs ->
          returnE (List.map fst fields :: fs)
        else errorE ("get_fields: class "^super^" not defined") 
      | Class (_,_,_,_,_)::cs'  | Interface(_,_)::cs' | Module(_,_,_)::cs' ->
        get_fields c_name cs'
  in  
  (* Return all visible methods from class c_name *)
  let rec get_methods c_name fss = function
    | [] -> returnE []
    | Class (name,super,_impl,_fields,methods)::_  when name=c_name ->
       if class_defined super cs
       then get_methods super (List.tl fss) cs >>? fun ms ->
      returnE @@ (List.map (fun (Method(n,_ret_type,pars,body))
                  -> (n,(List.map fst pars,body,super,List.flatten fss)))
                    methods) @ ms
       else errorE ("get_methods: class "^super^" not defined") 
    | Class (_,_,_,_,_)::cs'  | Interface(_,_)::cs' | Module(_,_,_)::cs'
      -> get_methods c_name fss cs'
  in
  (* Build class environment *)
  let rec initialize_class_env' = function
      | [] -> returnE ()
      | Class (name,super,_impl,fields,methods)::cs'  ->
        get_fields super cs >>? fun super_fs ->
        let fss = (List.map fst fields) :: super_fs
        in get_methods super (List.tl fss) cs >>? fun super_ms ->        
        let ms = (List.map (fun (Method(n,_ret_type,pars,body))
                                -> (n,(List.map fst pars,body,super,List.flatten fss)))
                       methods) @ super_ms
        in
        g_class_and_iface_env := (name,ClassD (super,List.flatten fss,ms))::!g_class_and_iface_env;
        initialize_class_env' cs'
      | Interface(name,abs_methods)::cs' -> (* ignore interfaces *)
        let am_decls = List.map (fun (MethodAbs(mname,_ty, idots)) -> (mname,(List.map fst idots,Int 0,"",[]))) abs_methods
        in g_class_and_iface_env := (name,IfaceD am_decls)::!g_class_and_iface_env; 
        initialize_class_env' cs'  
      | Module(_,_,_)::cs' ->
        initialize_class_env' cs' 
  in initialize_class_env' cs

let slice fs env =
  (* return env >>+ string_of_env >>= fun senv -> *)
  (* print_string  @@ "Slicing:" ^String.concat "," fs *)
  (*                  ^ "\n" ^ senv ^"\n"; *)
  let rec slice' fs acc env =
    match fs, env with
    | [],_ -> acc
    | id::ids, ExtendEnv(id',ev,tail) when id=id' ->
      slice' ids (ExtendEnv(id',ev,acc)) tail
    | _,_ -> failwith @@ 
      "slice: ids different or lists have different lengths "
  in
  let new_env = (slice' (List.rev fs) EmptyEnv env) 
  in (* print_string @@ "Result is:" ^(string_of_env' new_env) ^"\n"; *)
  return new_env

let new_env : string list -> env ea_result  =
  fun fs ->
  let rec new_env' fs =
    match fs with
    | [] -> lookup_env 
    | id::ids ->
      extend_env id (RefVal (Store.new_ref g_store (NumVal 0))) >>+
      new_env' ids
  in return EmptyEnv >>+ new_env' fs    

let lookup_method : string -> string -> decl_env -> method_decl option =
  fun c_name m_name c_env ->
  match List.assoc_opt c_name c_env with
  | None -> None
  | Some (ClassD (_super,_fs,ms)) -> List.assoc_opt m_name ms
  | Some (IfaceD _) -> assert false

let rec apply_method : string -> exp_val -> exp_val list ->
  method_decl -> exp_val ea_result =
  fun m_name self args (pars,body,super,fs) -> 
  let l = Store.new_ref g_store self (* allocate self *)
  and l_args = List.map (fun ev -> RefVal (Store.new_ref g_store ev))
      args (* allocate args, as in IMPLICIT-REFS *)
  in let l' = Store.new_ref g_store (StringVal super)
  (* allocate name of superclass *)
  in
  if List.length args<> List.length pars
  then error (m_name ^": args and params have different lengths")
  else
    obj_of_objectVal self >>= fun  (_c_name,env) ->
    slice fs env >>+
    extend_env_list ("_super"::"_self"::pars) ((RefVal l')
                                               ::(RefVal l)::l_args) >>+
    eval_expr body 
and   
  eval_expr : expr -> exp_val ea_result =
  fun e ->
  match e with
  | Int(n) -> return @@ NumVal n
  | Var(id) -> 
    apply_env id >>=
    int_of_refVal >>= fun l ->
    Store.deref g_store l >>= fun ev ->
    return ev
  | Add(e1,e2) ->
    eval_expr e1 >>=
    int_of_numVal >>= fun n1 ->
    eval_expr e2 >>=
    int_of_numVal >>= fun n2 ->
    return @@ NumVal (n1+n2)
  | Sub(e1,e2) ->
    eval_expr e1 >>=
    int_of_numVal >>= fun n1 ->
    eval_expr e2 >>=
    int_of_numVal >>= fun n2 ->
    return @@ NumVal (n1-n2)
  | Mul(e1,e2) ->
    eval_expr e1 >>=
    int_of_numVal >>= fun n1 ->
    eval_expr e2 >>=
    int_of_numVal >>= fun n2 ->
    return @@ NumVal (n1*n2)
  | Div(e1,e2) ->
    eval_expr e1 >>=
    int_of_numVal >>= fun n1 ->
    eval_expr e2 >>=
    int_of_numVal >>= fun n2 ->
    if n2==0
    then error "Division by zero"
    else return @@ NumVal (n1/n2)
  | Let(v,def,body) ->
    eval_expr def >>= fun ev ->
    let l = Store.new_ref g_store ev
    in extend_env v (RefVal l) >>+
    eval_expr body
  | ITE(e1,e2,e3) ->
    eval_expr e1 >>=
    bool_of_boolVal >>= fun b ->
    if b
    then eval_expr e2
    else eval_expr e3
  | IsZero(e) ->
    eval_expr e >>=
    int_of_numVal >>= fun n ->
    return @@ BoolVal (n = 0)
  | Pair(e1,e2) ->
    eval_expr e1 >>= fun ev1 ->
    eval_expr e2 >>= fun ev2 ->
    return @@ PairVal(ev1,ev2)
  | Fst(e) ->
    eval_expr e >>=
    pair_of_pairVal >>= fun p ->
    return @@ fst p
  | Snd(e) ->
    eval_expr e >>=
    pair_of_pairVal >>= fun p ->
    return @@ snd p
  | Proc(id,_,e)  ->
    lookup_env >>= fun en ->
    return @@ ProcVal(id,e,en)
  | App(e1,e2)  ->
    eval_expr e1 >>= 
    clos_of_procVal >>= fun (id,e,en) ->
    eval_expr e2 >>= fun ev ->
    let l = Store.new_ref g_store ev
    in return en >>+
    extend_env id (RefVal l) >>+
    eval_expr e
  | Letrec([(id,par,_tParam,_tRes,e)],target) ->
    let l = Store.new_ref g_store UnitVal in
    extend_env id (RefVal l) >>+
    (lookup_env >>= fun env ->
     Store.set_ref g_store l (ProcVal(par,e,env)) >>= fun _ ->
     eval_expr target
    )
  (* Mutable references operations *)
  | Set(id,e) ->
    eval_expr e >>= fun ev ->
    apply_env id >>=
    int_of_refVal >>= fun l ->
    Store.set_ref g_store l ev >>= fun _ ->
    return UnitVal
  | BeginEnd([]) ->
    return UnitVal
  | BeginEnd(es) -> 
    eval_exprs es >>= fun vs ->
    return (List.hd (List.rev vs))
  | Unit ->
    return UnitVal
  (* SOOL operations *)
  | NewObject(c_name,es) ->
    (match List.assoc_opt c_name !g_class_and_iface_env with
     | None -> error ("NewObject: lookup_class: class "^c_name^" not found")
     | Some (IfaceD _) -> error ("NewObject: cannot instantiate interfaces")  
     | Some (ClassD (_super,fields,methods)) -> 
       eval_exprs es >>= fun args ->
       new_env fields >>= fun env ->
       let self = ObjectVal(c_name,env)
       in (match List.assoc_opt "initialize" methods with
           | None -> return self
           | Some m -> apply_method "initialize" self args m >>= fun _ ->
             return self))
  | Send(e,m_name,es) ->
    eval_expr e >>= fun self ->
    obj_of_objectVal self >>= fun (c_name,_) ->
    eval_exprs es >>= fun args ->
    (match lookup_method c_name m_name !g_class_and_iface_env with
     | None -> error "Method not found"
     | Some m -> apply_method m_name self args m)
  | Self ->
    eval_expr (Var "_self")
  | Super(m_name,es) ->
    eval_exprs es >>= fun args ->
    eval_expr (Var "_super") >>=
    string_of_stringVal >>= fun c_name ->
    eval_expr (Var "_self") >>= fun self ->
    (match lookup_method c_name m_name !g_class_and_iface_env with
     | None -> error "Method not found"
     | Some m -> apply_method m_name self args m)
  (* List operations* *)
  | List(es) ->
    eval_exprs es >>= fun args ->
    return @@ ListVal args
  | Cons(e1,e2) ->
    eval_expr e1 >>= fun ev ->
    eval_expr e2 >>=
    list_of_listVal >>= fun l ->
    return @@ ListVal (ev::l)
  | Hd(e) ->
    eval_expr e >>=
    list_of_listVal >>= fun l ->
    return @@ List.hd l
  | Tl(e) ->
    eval_expr e >>=
    list_of_listVal >>= fun l ->
    return @@ ListVal (List.tl l)
  | IsEmpty(e) ->
    eval_expr e >>=
    list_of_listVal >>= fun l ->
    return @@ BoolVal (l=[])   
  (* Debug *)
  | Debug(_e) ->
    string_of_env >>= fun str_env ->
    let str_store = Store.string_of_store string_of_expval g_store
    in (print_endline (str_env^"\n"^str_store);
        error "Reached breakpoint")
  | _ -> failwith ("eval_expr: Not implemented: "^string_of_expr e)
and
  eval_exprs : expr list -> exp_val list ea_result =
  fun es ->
  match es with
  | [] -> return []
  | h::t ->
    eval_expr h >>= fun ev ->
    eval_exprs t >>= fun evs ->
    return (ev::evs)
and
  eval_prog : prog -> exp_val result =
  fun (AProg(cs, e)) ->
  initialize_class_and_iface_env cs >>? fun _ ->  (* Step 1 *) 
  eval_expr e EmptyEnv                  (* Step 2 *)

(** [interp s] evaluates program [s] *)
let interp (s: string) : exp_val result = 
  s |> parse |> eval_prog 

(** [interpf file_name] evaluates program in file [file_name] *)
let interpf (file_name: string) : exp_val result = 
  file_name |> parsef |> eval_prog
